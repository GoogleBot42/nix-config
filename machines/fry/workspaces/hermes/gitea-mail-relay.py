"""Feed Gitea notification mail to Hermes, one thread at a time.

The mailbox is the queue. Gitea mail is moved from INBOX to the Gitea folder
and stays unread there until a Hermes run for it completes, so a run that
dies (model quota, gateway restart) is retried instead of lost:

  unread             waiting, or being worked on
  read               done (keyword HermesDone) or nothing to do (HermesSkipped)
  unread + flagged   gave up after repeated failures (keyword HermesFailed);
                     clear the flag and the keyword to queue it again

Hermes' own email platform cannot take this mail: it drops every message from
a no-reply sender or with list headers.
"""

import email
import email.header
import email.utils
import hashlib
import imaplib
import json
import os
import re
import sys
import time
import urllib.error
import urllib.request

ADDRESS = os.environ["EMAIL_ADDRESS"]
PASSWORD = os.environ["EMAIL_PASSWORD"]
IMAP_HOST = os.environ["EMAIL_IMAP_HOST"]
IMAP_PORT = int(os.environ.get("EMAIL_IMAP_PORT", "993"))
API_URL = os.environ.get("HERMES_API_URL", "http://127.0.0.1:8642")
API_KEY = os.environ["API_SERVER_KEY"]
GITEA_USER = os.environ.get("GITEA_USER", "agent")
WORKSPACE = os.environ.get("HERMES_WORKSPACE", "/home/googlebot/workspace")
STATE_FILE = os.path.join(os.environ.get("STATE_DIRECTORY", "."), "state.json")
DRY_RUN = "--dry-run" in sys.argv

FOLDER = "Gitea"
POLL_SECONDS = 60
RUN_POLL_SECONDS = 15
RUN_TIMEOUT_SECONDS = 3 * 3600
MAX_ATTEMPTS = 3
QUOTA_BACKOFF_SECONDS = 900
QUOTA_RE = re.compile(r"usage limit|rate limit|HTTP 429|RateLimitError|quota", re.I)
# Hermes reports an exhausted provider as a short, successful final answer.
PROVIDER_FAILURE_RE = re.compile(r"API call failed after \d+ retries", re.I)
NO_ACTION_RE = re.compile(r"^\*?@?[\w.-]+\*? (merged #\d+|closed #\d+|pushed \d+ commits? to )", re.I)


def log(*parts):
    print(*parts, flush=True)


def load_state():
    try:
        with open(STATE_FILE) as f:
            return json.load(f)
    except (OSError, ValueError):
        return {}


def save_state(state):
    if DRY_RUN:
        return
    tmp = STATE_FILE + ".tmp"
    with open(tmp, "w") as f:
        json.dump(state, f)
    os.replace(tmp, STATE_FILE)


def connect():
    imap = imaplib.IMAP4_SSL(IMAP_HOST, IMAP_PORT)
    imap.login(ADDRESS, PASSWORD)
    return imap


def uids(data):
    return [u.decode() for u in (data[0] or b"").split()]


def from_gitea(imap, uid):
    _, fetched = imap.uid("fetch", uid, "(BODY.PEEK[HEADER.FIELDS (X-GITEA-RECIPIENT)])")
    return bool(fetched and isinstance(fetched[0], tuple) and fetched[0][1].strip())


def intake(imap, state):
    """Move new Gitea mail out of INBOX and mark it unread in the queue."""
    if not DRY_RUN:
        imap.create(FOLDER)  # NO when it already exists
    imap.select("INBOX", readonly=DRY_RUN)
    validity = imap.response("UIDVALIDITY")[1][0].decode()
    next_uid = int(imap.response("UIDNEXT")[1][0])
    inbox = state.get("inbox")
    if not inbox or inbox["uidvalidity"] != validity:
        # Mail that predates the relay is history, not work.
        state["inbox"] = {"uidvalidity": validity, "last_uid": next_uid - 1}
        save_state(state)
        log(f"intake starts after INBOX uid {next_uid - 1}")
        return
    last = inbox["last_uid"]
    if next_uid - 1 > last:
        _, data = imap.uid("search", None, f"UID {last + 1}:*")
        new = [u for u in uids(data) if int(u) > last and from_gitea(imap, u)]
        if new:
            log(f"moving {len(new)} Gitea message(s) to {FOLDER}")
            if not DRY_RUN:
                typ, resp = imap.uid("MOVE", ",".join(new), FOLDER)
                if typ != "OK":
                    raise RuntimeError(f"MOVE failed: {resp}")
        inbox["last_uid"] = next_uid - 1
        save_state(state)
    # The email platform may have marked a message read before it was moved.
    imap.select(FOLDER, readonly=DRY_RUN)
    _, data = imap.uid("search", None, "UNKEYWORD", "HermesQueued")
    fresh = uids(data)
    if fresh and not DRY_RUN:
        imap.uid("store", ",".join(fresh), "-FLAGS", "(\\Seen)")
        imap.uid("store", ",".join(fresh), "+FLAGS", "(HermesQueued)")


def header(msg, name):
    raw = msg.get(name, "")
    try:
        return " ".join(str(email.header.make_header(email.header.decode_header(raw))).split())
    except Exception:
        return " ".join(raw.split())


def text_body(msg):
    for part in msg.walk():
        if part.get_content_type() == "text/plain":
            payload = part.get_payload(decode=True) or b""
            return payload.decode(part.get_content_charset() or "utf-8", errors="replace").strip()
    return ""


def parse(uid, raw):
    msg = email.message_from_bytes(raw)
    message_id = header(msg, "Message-ID")
    subject = header(msg, "Subject")
    repo = header(msg, "X-Gitea-Repository-Path")
    actions = "/actions/runs/" in message_id
    if actions:
        # One thread per branch, so repeated failures of a branch arrive together.
        branch = re.search(r"\(([^()\s]+) - [0-9a-f]+\)\s*$", subject)
        thread = f"{repo}/actions/{branch.group(1) if branch else message_id}"
    else:
        thread = (header(msg, "References").split() or [message_id])[0]
    return {
        "uid": uid,
        "id": message_id,
        "thread": thread,
        "actions": actions,
        "repo": repo,
        "sender": header(msg, "X-Gitea-Sender"),
        "subject": subject,
        "date": header(msg, "Date"),
        "link": header(msg, "X-Gitea-Issue-Link"),
        "body": text_body(msg),
    }


def skip_reason(item):
    if item["actions"]:
        if not re.search(r"\]\s*Failure:", item["subject"]):
            return "workflow run did not fail"
        return None
    if item["sender"] == GITEA_USER:
        return "own activity"
    if NO_ACTION_RE.match(item["body"]):
        return "merge, close or push notice"
    return None


def pending(imap):
    imap.select(FOLDER, readonly=DRY_RUN)
    _, data = imap.uid("search", None, "UNSEEN", "UNKEYWORD", "HermesFailed")
    items = []
    for uid in uids(data):
        _, fetched = imap.uid("fetch", uid, "(BODY.PEEK[])")
        if fetched and isinstance(fetched[0], tuple):
            items.append(parse(uid, fetched[0][1]))
    return items


def mark(imap, items, flags):
    if DRY_RUN or not items:
        return
    imap.select(FOLDER)
    imap.uid("store", ",".join(i["uid"] for i in items), "+FLAGS", f"({flags})")


def build_prompt(items):
    parts = [
        f"Gitea sent the `{GITEA_USER}` account {len(items)} notification(s) on one thread, oldest first.",
        "",
    ]
    for n, item in enumerate(items, 1):
        parts += [
            f"--- notification {n}",
            f"Repository: {item['repo']}",
            f"From Gitea user: {item['sender']}",
            f"Date: {item['date']}",
            f"Subject: {item['subject']}",
            f"Link: {item['link'] or '(see body)'}",
            "Body:",
            item["body"][:20000],
            "",
        ]
    parts += [
        "--- what to do",
        "Load the gitea-pr-workflow skill, and systematic-debugging for failures. Act through the",
        "Gitea API with GITEA_TOKEN; nobody reads a reply to this message.",
        "",
        "1. Look at the current state first. A notification can be stale: the PR merged or closed, a",
        "   newer run of the same workflow passed, or the request was already handled. Then do nothing.",
        "2. A comment that asks for a change: make it in the local checkout",
        f"   ({WORKSPACE}/<repository name>), verify it, commit, push to the PR branch, then say on the",
        "   PR what changed.",
        "3. A comment that asks a question: investigate and answer on the PR.",
        "4. A failed workflow run: read the job log, find the root cause, fix it and push. Comment on the",
        "   affected PR; open one if the failure is on the default branch.",
        "5. A build only counts as verified when it ran in the Nix sandbox (`nix config show sandbox`",
        "   prints true). Say so explicitly when you could not verify that way.",
        "6. When blocked, comment on the PR with the blocker and the next concrete step.",
        "",
        "Finish with one line saying what you did.",
    ]
    return "\n".join(parts)


def api(method, path, body=None, headers=None):
    request = urllib.request.Request(
        API_URL + path,
        data=None if body is None else json.dumps(body).encode(),
        method=method,
        headers={"Authorization": f"Bearer {API_KEY}", "Content-Type": "application/json", **(headers or {})},
    )
    with urllib.request.urlopen(request, timeout=60) as response:
        return json.loads(response.read() or b"{}")


def run(items):
    """Returns (outcome, detail): outcome is done, quota, failed or later."""
    prompt = build_prompt(items)
    key = hashlib.sha256("\n".join(sorted(i["id"] for i in items)).encode()).hexdigest()
    try:
        started = api("POST", "/v1/runs", {"input": prompt}, {"Idempotency-Key": key})
    except urllib.error.HTTPError as e:
        return "later", f"run not admitted: HTTP {e.code} {e.read()[:200]!r}"
    except OSError as e:
        return "later", f"Hermes API unreachable: {e}"
    run_id = started.get("run_id")
    if not run_id:
        return "later", f"no run id in {started}"
    log(f"  run {run_id}")
    deadline = time.monotonic() + RUN_TIMEOUT_SECONDS
    status = started
    while status.get("status") not in ("completed", "failed", "cancelled", "interrupted"):
        if time.monotonic() > deadline:
            try:
                api("POST", f"/v1/runs/{run_id}/stop", {})
            except OSError:
                pass
            return "failed", "timed out"
        time.sleep(RUN_POLL_SECONDS)
        try:
            status = api("GET", f"/v1/runs/{run_id}")
        except urllib.error.HTTPError as e:
            return "later", f"run status lost: HTTP {e.code}"
        except OSError:
            continue
    output = str(status.get("output") or "")
    error = str(status.get("error") or "")
    if status["status"] == "completed" and not PROVIDER_FAILURE_RE.search(output[:400]):
        return "done", output.strip()[-300:]
    detail = (error or output or status["status"])[:600]
    return ("quota" if QUOTA_RE.search(detail) else "failed"), detail


def quota_wait(detail):
    hint = re.search(r"resets_in_seconds'?:\s*(\d+)", detail)
    return min(int(hint.group(1)) + 60, 6 * 3600) if hint else QUOTA_BACKOFF_SECONDS


def cycle(state):
    """Handle at most one thread; returns seconds to wait before the next cycle."""
    imap = connect()
    try:
        intake(imap, state)
        items = pending(imap)
        skipped = [(i, skip_reason(i)) for i in items]
        for item, reason in skipped:
            if reason:
                log(f"skip ({reason}): {item['subject']}")
        mark(imap, [i for i, reason in skipped if reason], "\\Seen HermesSkipped")
        items = [i for i, reason in skipped if not reason]
        if not items:
            return POLL_SECONDS
        thread = items[0]["thread"]
        group = [i for i in items if i["thread"] == thread]
        log(f"thread {thread}: {len(group)} message(s), {len(items) - len(group)} more waiting")
        for item in group:
            log(f"  {item['sender']}: {item['subject']}")
        if DRY_RUN:
            log(build_prompt(group))
            return None
    finally:
        try:
            imap.logout()
        except Exception:
            pass

    outcome, detail = run(group)
    log(f"  {outcome}: {detail}")
    attempts = state.setdefault("attempts", {})
    imap = connect()
    try:
        if outcome == "done":
            mark(imap, group, "\\Seen HermesDone")
            attempts.pop(thread, None)
            wait = 0
        elif outcome == "quota":
            wait = quota_wait(detail)
            log(f"  model quota exhausted; retrying in {wait}s")
        elif outcome == "failed":
            attempts[thread] = attempts.get(thread, 0) + 1
            wait = POLL_SECONDS
            if attempts[thread] >= MAX_ATTEMPTS:
                log(f"  giving up after {MAX_ATTEMPTS} attempts")
                mark(imap, group, "\\Flagged HermesFailed")
                attempts.pop(thread, None)
        else:
            wait = POLL_SECONDS
    finally:
        try:
            imap.logout()
        except Exception:
            pass
    save_state(state)
    return wait


def main():
    state = load_state()
    while True:
        try:
            wait = cycle(state)
        except (imaplib.IMAP4.error, OSError, RuntimeError) as e:
            log(f"error: {e}")
            wait = POLL_SECONDS
        if DRY_RUN:
            return
        time.sleep(wait)


if __name__ == "__main__":
    main()
