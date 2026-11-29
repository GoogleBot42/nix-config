# Steam Input layout files (controller_mappings VDF, version 3) from a
# compact description, so a layout reads as "what each control does" rather
# than four hundred lines of activator boilerplate.
#
#   mkLayout {
#     title = "...";  description = "...";  controllerType = "controller_neptune";
#     groups = [
#       { id = 0; source = "button_diamond"; mode = "four_buttons";
#         inputs.button_a = "xinput_button A"; ... }
#       { id = 6; source = "right_trigger"; mode = "trigger"; modeshift = true;
#         inputs.click = "mouse_button LEFT"; }
#     ];
#   }
#
# Every input binds on a full press. A group with `modeshift = true` is
# applied to its source only while a `mode_shift <source> <id>` binding is
# held elsewhere.
{ lib }:

let
  quote = s: "\"${s}\"";
  kv = indent: k: v: "${indent}${quote k}\t\t${quote v}";

  block = indent: name: body: ''
    ${indent}${quote name}
    ${indent}{
    ${body}${indent}}
  '';

  inputBlock = indent: name: binding: block indent name (
    block "${indent}\t" "activators" (
      block "${indent}\t\t" "Full_Press" (
        block "${indent}\t\t\t" "bindings" (kv "${indent}\t\t\t\t" "binding" binding + "\n")
      )
    )
  );

  settingsBlock = indent: settings:
    lib.optionalString (settings != { }) (block indent "settings"
      (lib.concatStrings (lib.mapAttrsToList (k: v: kv "${indent}\t" k (toString v) + "\n") settings)));

  groupBlock = g: block "\t" "group" (
    kv "\t\t" "id" (toString g.id) + "\n"
    + kv "\t\t" "mode" g.mode + "\n"
    + block "\t\t" "inputs" (lib.concatStrings (lib.mapAttrsToList (inputBlock "\t\t\t") (g.inputs or { })))
    + settingsBlock "\t\t" (g.settings or { })
  );

  sourceBinding = g: kv "\t\t\t" (toString g.id)
    "${g.source} active${lib.optionalString (g.modeshift or false) " modeshift"}";
in
{ title, description, controllerType, groups }:
''
  "controller_mappings"
  {
  ${kv "\t" "version" "3"}
  ${kv "\t" "title" title}
  ${kv "\t" "description" description}
  ${kv "\t" "controller_type" controllerType}
  ${block "\t" "actions" (block "\t\t" "Default" (kv "\t\t\t" "title" "Default" + "\n" + kv "\t\t\t" "legacy_set" "1" + "\n"))}
  ${block "\t" "action_layers" ""}
  ${lib.concatMapStrings groupBlock groups}
  ${block "\t" "preset" (
    kv "\t\t" "id" "0" + "\n"
    + kv "\t\t" "name" "Default" + "\n"
    + block "\t\t" "group_source_bindings" (lib.concatMapStrings (g: sourceBinding g + "\n") groups)
  )}
  ${block "\t" "settings" ""}
  }
''
