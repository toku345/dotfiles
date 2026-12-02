def text: type == "string" and length > 0;

def casks($command; $key):
  if length == 1 and (.[0] | type == "object" and (.casks | type == "array"))
     and all(.[0].casks[]; type == "object" and (.[$key] | text))
  then .[0].casks
  else error("brew \($command): unexpected Cask JSON")
  end;

def disposition($status; $reasons): {status: $status, reasons: $reasons};

def artifact_reasons:
  if type != "array" or (all(.[]; type == "object" and length > 0) | not)
  then ["artifact_metadata_unavailable"]
  else
    [ .[] |
      (keys[] | select(test("^(pkg|installer|service|((uninstall_)?(pre|post)flight)(_steps)?)$"))),
      (if has("uninstall") then
         if (.uninstall | type == "array" and length > 0 and all(.[]; type == "object"))
         then .uninstall[] | keys[] | select(. == "script" or . == "early_script" or . == "launchctl")
              | "uninstall_\(.)"
         else "artifact_metadata_unavailable"
         end
       else empty end)
    ] | unique
  end;

def valid_metadata:
  (.tap | text) and (.installed | text) and (.version | text)
  and (.deprecated | type == "boolean") and (.disabled | type == "boolean")
  and (.pinned | type == "boolean")
  and has("auto_updates") and (.auto_updates | . == null or type == "boolean");

def agrees_with($current):
  .current_version == $current.version and .pinned == $current.pinned
  and (.installed_versions | type == "array" and length > 0 and all(.[]; text))
  and (.installed_versions | index($current.installed)) != null;

def policy($token; $update):
  if .disabled or .deprecated then
    disposition("deprecated_or_disabled"; [if .disabled then "disabled" else "deprecated" end])
    + {replacements: (if .disabled then [.disable_replacement_formula, .disable_replacement_cask]
                      else [.deprecation_replacement_formula, .deprecation_replacement_cask]
                      end | map(select(text)))}
  elif $token == "codex" or $token == "claude-code" or $token == "claude-code@latest" then
    disposition("manual_timing"; ["user_managed"])
  elif .auto_updates then disposition("app_managed"; ["auto_updates"])
  else
    ([ if .pinned then "pinned" else empty end,
       if .tap != "homebrew/cask" then "third_party_tap" else empty end,
       if .version == "latest" then "unfixed_version" else empty end,
       if (.sha256 | type == "string" and test("^[[:xdigit:]]{64}$")) then empty
       else "sha256_unavailable" end
     ] + (.artifacts | artifact_reasons)) as $reasons
    | if $reasons != [] then disposition("needs_review"; $reasons)
      elif $update != null then disposition("manual_check_candidate"; ["dependencies_and_old_version_unchecked"])
      else disposition("not_reported"; ["not_listed_by_outdated"])
      end
  end;

($names | split("\n") | map(select(length > 0))) as $listed
| ($info | casks("info"; "token")) as $installed
| ($outdated | casks("outdated"; "name")) as $updates
| {
  casks: [
    ($listed + ($installed | map(.token)) + ($updates | map(.name)) | unique[]) as $token
    | ($listed | map(select(. == $token)) | length) as $list_count
    | ($installed | map(select(.token == $token))) as $matches
    | ($updates | map(select(.name == $token))) as $candidates
    | (if ($matches | length) == 1 then $matches[0] else null end) as $current
    | (if ($candidates | length) == 1 then $candidates[0] else null end) as $update
    | {token: $token, tap: $current.tap, installed_version: $current.installed,
       candidate_version: $update.current_version}
      + (if $list_count != 1 or $current == null or ($candidates | length) > 1 then
           disposition("needs_review"; ["inventory_mismatch"])
           + (if $list_count == 1 and ($matches | length) == 0 then
                [$installed[] | select((.old_tokens | type) == "array")
                  | select((.old_tokens | index($token)) != null) | .token] as $aliases
                | if ($aliases | length) == 1 then {possible_current_token: $aliases[0]} else {} end
              else {} end)
         elif ($current | valid_metadata | not) then
           disposition("needs_review"; ["metadata_unavailable"])
         elif $update != null and ($update | agrees_with($current) | not) then
           disposition("needs_review"; ["outdated_metadata_mismatch"])
         else $current | policy($token; $update)
         end)
  ]
}
