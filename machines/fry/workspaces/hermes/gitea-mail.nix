{ config, lib, pkgs, ... }:

# Gitea events reach Hermes as the notification mail Gitea sends the `agent`
# account: PR comments, reviews and failed workflow runs of every repository
# that account watches or takes part in. Subscribing Hermes to something new
# is a Gitea watch, and the Gitea folder of the mailbox shows what arrived and
# what is still waiting. See gitea-mail-relay.py for the queue states.

let
  hermesUser = "googlebot";
  hermesGroup = "users";
  hermesStateDir = "/var/lib/hermes";
  stateDir = "${hermesStateDir}/gitea-mail";
  hermesEnv = config.services.hermes-agent.environment;

  # Webhook routes for the same events would hand each one to Hermes a second
  # time, and without the retry the mail queue gives.
  retiredWebhookRoutes = [ "gitea-pr-comments" "gitea-build-failures" ];
in
{
  systemd.tmpfiles.rules = [
    "d ${stateDir} 0700 ${hermesUser} ${hermesGroup} -"
  ];

  systemd.services.gitea-webhook-routes-retired = {
    description = "Remove Hermes webhook routes for Gitea events";
    wantedBy = [ "multi-user.target" ];
    before = [ "hermes-agent.service" ];
    serviceConfig = {
      Type = "oneshot";
      User = hermesUser;
      Group = hermesGroup;
      Environment = [ "HERMES_HOME=${hermesStateDir}/.hermes" ];
    };
    script = lib.concatMapStrings
      (route: ''
        /run/current-system/sw/bin/hermes webhook remove ${lib.escapeShellArg route} >/dev/null 2>&1 || true
      '')
      retiredWebhookRoutes;
  };

  systemd.services.gitea-mail-relay = {
    description = "Hand Gitea notification mail to Hermes";
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" "hermes-agent.service" ];
    wants = [ "network-online.target" "hermes-agent.service" ];
    environment = {
      inherit (hermesEnv) EMAIL_ADDRESS EMAIL_IMAP_HOST EMAIL_IMAP_PORT;
      HERMES_API_URL = "http://127.0.0.1:${hermesEnv.API_SERVER_PORT}";
      HERMES_WORKSPACE = config.services.hermes-agent.workingDirectory;
      GITEA_USER = "agent";
      STATE_DIRECTORY = stateDir;
      PYTHONUNBUFFERED = "1";
    };
    serviceConfig = {
      User = hermesUser;
      Group = hermesGroup;
      Restart = "always";
      RestartSec = "30";
      # EMAIL_PASSWORD and API_SERVER_KEY
      EnvironmentFile = "/etc/hermes-env";
      ExecStart = "${pkgs.python3}/bin/python3 ${./gitea-mail-relay.py}";
    };
  };
}
