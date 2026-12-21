(** Configuration types for Reviewotron: per-repo settings, auth, and secrets. *)

open Jsonkit.Primitives

(** Vulnerability class for security analysis routing. *)
type vuln_class =
  | Injection
  | Xss
  | Command_injection
  | Authn
  | Authz
  | Ssrf
  | Path_traversal
  | Policy_regression

let vuln_class_equal a b =
  match a, b with
  | Injection, Injection
  | Xss, Xss
  | Command_injection, Command_injection
  | Authn, Authn
  | Authz, Authz
  | Ssrf, Ssrf
  | Path_traversal, Path_traversal
  | Policy_regression, Policy_regression ->
    true
  | (Injection | Xss | Command_injection | Authn | Authz | Ssrf | Path_traversal | Policy_regression), _ -> false

let vuln_class_to_string = function
  | Injection -> "injection"
  | Xss -> "xss"
  | Command_injection -> "command_injection"
  | Authn -> "authn"
  | Authz -> "authz"
  | Ssrf -> "ssrf"
  | Path_traversal -> "path_traversal"
  | Policy_regression -> "policy_regression"

let vuln_class_to_json vc = `String (vuln_class_to_string vc)

let vuln_class_of_json = function
  | `String "injection" -> Injection
  | `String "xss" -> Xss
  | `String "command_injection" -> Command_injection
  | `String "authn" -> Authn
  | `String "authz" -> Authz
  | `String "ssrf" -> Ssrf
  | `String "path_traversal" -> Path_traversal
  | `String "policy_regression" -> Policy_regression
  | json -> Jsonkit.of_json_error ~json "expected a vuln_class string"

(** All supported vulnerability classes. *)
let all_vuln_classes = [ Injection; Xss; Command_injection; Authn; Authz; Ssrf; Path_traversal; Policy_regression ]

(* Schema for a variant serialized as one of a fixed set of lowercase strings. *)
let string_enum_jsonschema ~enum ~description : Yojson.Basic.t =
  `Assoc
    [ "type", `String "string"; "enum", `List (List.map (fun s -> `String s) enum); "description", `String description ]

let vuln_class_jsonschema =
  string_enum_jsonschema
    ~enum:(List.map vuln_class_to_string all_vuln_classes)
    ~description:"Vulnerability class scanned by the security plugin."

(** Confidence level for triage signals and analysis findings. *)
type confidence =
  | High
  | Medium
  | Low

let confidence_to_string = function
  | High -> "high"
  | Medium -> "medium"
  | Low -> "low"

let all_confidences = [ High; Medium; Low ]

(** Numeric rank for confidence levels — higher means more confident.
    Used to compare against a configured threshold. *)
let confidence_rank = function
  | High -> 3
  | Medium -> 2
  | Low -> 1

let confidence_to_json c = `String (confidence_to_string c)

let confidence_of_json = function
  | `String "high" -> High
  | `String "medium" -> Medium
  | `String "low" -> Low
  | json -> Jsonkit.of_json_error ~json "expected a confidence string"

let confidence_jsonschema =
  string_enum_jsonschema
    ~enum:(List.map confidence_to_string all_confidences)
    ~description:"Confidence level: high, medium, or low."

(** How the decision model takes part in security triage. *)
type decision_triage_mode =
  | Off
  | Route
  | Gate

let all_decision_triage_modes = [ Off; Route; Gate ]

let decision_triage_mode_to_string = function
  | Off -> "off"
  | Route -> "route"
  | Gate -> "gate"

let decision_triage_mode_to_json mode = `String (decision_triage_mode_to_string mode)

let decision_triage_mode_of_json = function
  | `String "off" -> Off
  | `String "route" -> Route
  | `String "gate" -> Gate
  | json -> Jsonkit.of_json_error ~json "expected a decision_triage string: off, route, or gate"

let decision_triage_mode_jsonschema =
  string_enum_jsonschema
    ~enum:(List.map decision_triage_mode_to_string all_decision_triage_modes)
    ~description:"Decision-model triage mode: off, route, or gate."

(** Model performance tier for per-agent configuration in plugin settings.
    Structurally identical to {!Agent_runner.model_tier} but defined
    separately to avoid coupling config types to the agent runner. *)
type model_tier =
  | Fast
  | Standard
  | Strong

let model_tier_to_string = function
  | Fast -> "fast"
  | Standard -> "standard"
  | Strong -> "strong"

let model_tier_to_json mt = `String (model_tier_to_string mt)

let model_tier_of_json = function
  | `String "fast" -> Fast
  | `String "standard" -> Standard
  | `String "strong" -> Strong
  | json -> Jsonkit.of_json_error ~json "expected a model_tier string"

let all_model_tiers = [ Fast; Standard; Strong ]

let model_tier_jsonschema =
  string_enum_jsonschema
    ~enum:(List.map model_tier_to_string all_model_tiers)
    ~description:"Model tier: fast (Haiku), standard (Sonnet), or strong (Opus)."

(** Reasoning-effort levels shared by the configured providers. [Max] is
    intentionally absent because it is not available on both paths. *)
module Effort = struct
  type t =
    | Low
    | Medium
    | High
    | Xhigh

  let to_string = function
    | Low -> "low"
    | Medium -> "medium"
    | High -> "high"
    | Xhigh -> "xhigh"

  let t_to_json effort = `String (to_string effort)

  let to_json = t_to_json

  let t_of_json = function
    | `String "low" -> Low
    | `String "medium" -> Medium
    | `String "high" -> High
    | `String "xhigh" -> Xhigh
    | json -> Jsonkit.of_json_error ~json "expected an effort string"

  let of_json = t_of_json

  let t_jsonschema =
    string_enum_jsonschema ~enum:[ "low"; "medium"; "high"; "xhigh" ] ~description:"Reasoning effort level."
end

module Effort_setting = struct
  type t = Effort.t option

  let to_json = option_to_json Effort.to_json
  let of_json = option_of_json Effort.of_json
  let t_jsonschema = option_jsonschema Effort.t_jsonschema
end

(** Configuration for the general review plugin.

    The raw [@@deriving json] codec lives inside {!General_plugin_config_codec}
    so that the top-level [general_plugin_config_of_json] below can wrap it with
    validation. This ordering matters: {!review_plugins_config} (defined further
    down) is itself derived, and its generated decoder resolves the field
    decoder by the name [general_plugin_config_of_json] via ordinary name
    resolution at that point in the file. Because the validating wrapper is
    defined BEFORE {!review_plugins_config}, every real load path
    ([config_of_json] → [review_plugins_config_of_json] →
    [general_plugin_config_of_json]) goes through the validation. *)
module General_plugin_config_codec = struct
  type t = {
    enabled : bool; [@default true] [@jsonschema.description "Run the general LLM code review (default true)."]
    system_prompt_override : string option;
       [@option] [@jsonschema.description "Replace the general review system prompt entirely."]
    scout_enabled : bool;
       [@default true]
       [@jsonschema.description
         "Run the scout → deep-reviewer pipeline (default true). When false, fall back to the legacy single-pass \
          general review."]
    scout_model_tier : model_tier;
       [@default Standard] [@jsonschema.description "Model tier for the general scout agent."]
    deep_reviewer_model_tier : model_tier;
       [@default Strong] [@jsonschema.description "Model tier for the general deep-reviewer agent."]
    max_leads : int;
       [@default 10] [@jsonschema.description "Maximum investigation leads passed from the scout to the deep reviewer."]
    scout_effort : Effort_setting.t;
       [@default Some Effort.Xhigh]
       [@jsonschema.description
         "Reasoning effort for the general scout. Defaults to xhigh; set null to keep the provider default."]
    deep_reviewer_effort : Effort_setting.t;
       [@default Some Effort.Xhigh]
       [@jsonschema.description
         "Reasoning effort for the general deep reviewer, and for the single-pass review when the scout is off. \
          Defaults to xhigh; set null to keep the provider default."]
    validator_effort : Effort_setting.t;
       [@default Some Effort.Xhigh]
       [@jsonschema.description
         "Reasoning effort for the general validator. Defaults to xhigh; set null to keep the provider default."]
  }
  [@@deriving json, jsonschema]
end

type general_plugin_config = General_plugin_config_codec.t = {
  enabled : bool;
  system_prompt_override : string option;
  scout_enabled : bool;
  scout_model_tier : model_tier;
  deep_reviewer_model_tier : model_tier;
  max_leads : int;
  scout_effort : Effort_setting.t;
  deep_reviewer_effort : Effort_setting.t;
  validator_effort : Effort_setting.t;
}

let general_plugin_config_to_json = General_plugin_config_codec.to_json
let general_plugin_config_jsonschema = General_plugin_config_codec.t_jsonschema

(** Decode a {!general_plugin_config}, rejecting an out-of-range [max_leads].
    [max_leads] caps the investigation leads handed from the scout to the deep
    reviewer; a value below 1 is nonsensical: [0] silently disables the entire
    deep pass (the pipeline reads an empty lead list as "scout found nothing"),
    and a negative value silently defeats the cap. We fail fast at parse time
    rather than clamp, using the same [Jsonkit.of_json_error] idiom the
    derived decoders use so the failure propagates on the normal config-load
    error channel. *)
let general_plugin_config_of_json (json : Yojson.Basic.t) : general_plugin_config =
  let cfg = General_plugin_config_codec.of_json json in
  match cfg.max_leads with
  | n when n < 1 ->
    Jsonkit.of_json_error ~json
      (Printf.sprintf "max_leads must be >= 1 (got %d): 0 disables the deep review pass and negatives defeat the cap" n)
  | _ -> cfg

(** Configuration for the security review plugin. *)
type security_plugin_config = {
  enabled : bool;
     [@default false]
     [@jsonschema.description
       "Run the multi-agent security pipeline. Off by default for webhooks; on by default in local review-diff / \
        review-path mode (disable with --no-security)."]
  vuln_classes : vuln_class list;
     [@default all_vuln_classes] [@jsonschema.description "Vulnerability classes to scan for."]
  always_analyze_vuln_classes : vuln_class list;
     [@default []] [@jsonschema.description "Classes that bypass confidence_threshold (and are implicitly enabled)."]
  triage_model_tier : model_tier; [@default Fast] [@jsonschema.description "Model tier for the triage agent."]
  analysis_model_tier : model_tier;
     [@default Standard] [@jsonschema.description "Model tier for per-class analysis agents."]
  analysis_effort : Effort_setting.t;
     [@default Some Effort.Xhigh]
     [@jsonschema.description
       "Reasoning effort for per-class analysis agents. Defaults to xhigh; set null to keep the provider default."]
  validator_model_tier : model_tier;
     [@default Standard] [@jsonschema.description "Model tier for the adversarial validator."]
  validator_effort : Effort_setting.t;
     [@default Some Effort.Xhigh]
     [@jsonschema.description
       "Reasoning effort for the adversarial validator. Defaults to xhigh; set null to keep the provider default."]
  confidence_threshold : confidence;
     [@default Medium] [@jsonschema.description "Minimum triage confidence to trigger analysis."]
  decision_triage : decision_triage_mode option;
     [@option]
     [@jsonschema.description
       "How review_plugins.decision_model takes part in security triage. off: not at all. route: replace the primary \
        triage agent, falling back to it when the decision model is unavailable or skips a file. gate: run primary \
        triage, then require independent decision-model support before each vulnerability-class analysis; decision \
        errors fail open. Null (the default) means gate when reviews run through OpenRouter and off for other \
        providers."]
  decision_triage_threshold : float option;
     [@option]
     [@jsonschema.description
       "Minimum Noul probability, from 0 to 1, for the active decision_triage mode. Null uses the decision model's \
        calibrated value for that mode."]
  decision_validator_cascade_enabled : bool option;
     [@option]
     [@jsonschema.description
       "Allow high-certainty decision-model judgments over candidate findings and their exact diff evidence to bypass \
        the adversarial validator, and check validator confirmations against fetched source. Inconclusive judgments \
        and errors still run the validator. Null (the default) turns it on when reviews run through OpenRouter and \
        leaves it off for other providers."]
  decision_grouping_enabled : bool option;
     [@option]
     [@jsonschema.description
       "Use the decision model and a consolidation verifier to publish related confirmed security findings as \
        complete-link notification groups. Null (the default) turns it on when reviews run through OpenRouter and \
        leaves it off for other providers."]
  decision_grouping_threshold : float option;
     [@option]
     [@jsonschema.description
       "Minimum probability required in both orientations for consolidation proposals and notification grouping. Null \
        uses the decision model's calibrated value."]
  memory_max_tokens : int; [@default 5000] [@jsonschema.description "Target size limit for the repo security memory."]
  metrics_artifacts : bool;
     [@default false]
     [@jsonschema.description
       "Write compact security metrics artifacts (manifest.json, metrics.json, fetch_stats.json) under the per-review \
        debug directory. Off by default."]
  debug_artifacts : bool;
     [@default false]
     [@jsonschema.description
       "Write full redacted security debug artifacts, including stage inputs and outputs, under the per-review debug \
        directory. Sensitive and off by default."]
}
[@@deriving json, jsonschema]

let default_general_plugin_config =
  {
    enabled = true;
    system_prompt_override = None;
    scout_enabled = true;
    scout_model_tier = Standard;
    deep_reviewer_model_tier = Strong;
    max_leads = 10;
    scout_effort = Some Effort.Xhigh;
    deep_reviewer_effort = Some Effort.Xhigh;
    validator_effort = Some Effort.Xhigh;
  }

let default_security_plugin_config =
  {
    enabled = false;
    vuln_classes = all_vuln_classes;
    always_analyze_vuln_classes = [];
    triage_model_tier = Fast;
    analysis_model_tier = Standard;
    analysis_effort = Some Effort.Xhigh;
    validator_model_tier = Standard;
    validator_effort = Some Effort.Xhigh;
    confidence_threshold = Medium;
    decision_triage = None;
    decision_triage_threshold = None;
    decision_validator_cascade_enabled = None;
    decision_grouping_enabled = None;
    decision_grouping_threshold = None;
    memory_max_tokens = 5000;
    metrics_artifacts = false;
    debug_artifacts = false;
  }

(** Aggregated review plugin configuration. *)
type review_plugins_config = {
  decision_model : Decision_model.t;
     [@default Decision_model.default]
     [@jsonschema.description
       "Decision model for every decision_* feature, called through OpenRouter's Decisions API: gpt-6-luna (default) \
        or jev. Requires openrouter_decisions_api_key or openrouter_api_key."]
  decision_build_claim_guard_enabled : bool option;
     [@option]
     [@jsonschema.description
       "Use the decision model with post-change file context and exact-commit statuses to reject general findings \
        whose claimed deterministic build failure is directly contradicted. Null (the default) turns it on when \
        reviews run through OpenRouter and leaves it off for other providers."]
  decision_build_claim_guard_threshold : float option;
     [@option]
     [@jsonschema.description
       "Minimum probability, from 0 to 1, required to reject a false build claim. Null uses the decision model's \
        calibrated value."]
  decision_suggestion_guard_enabled : bool option;
     [@option]
     [@jsonschema.description
       "Use the decision model to remove mechanically defective suggested-fix payloads while preserving their \
        findings. Null (the default) turns it on when reviews run through OpenRouter and leaves it off for other \
        providers."]
  decision_suggestion_guard_threshold : float option;
     [@option]
     [@jsonschema.description
       "Minimum defect probability, from 0 to 1, required to challenge a suggested fix. The opposing mechanical \
        plausibility score must be at most one minus this value before the fix is removed. Null uses the decision \
        model's calibrated value."]
  general : general_plugin_config;
     [@default default_general_plugin_config] [@jsonschema.description "General code-review plugin settings."]
  security : security_plugin_config;
     [@default default_security_plugin_config] [@jsonschema.description "Security-analysis plugin settings."]
}
[@@deriving json, jsonschema]

let default_review_plugins_config =
  {
    decision_model = Decision_model.default;
    decision_build_claim_guard_enabled = None;
    decision_build_claim_guard_threshold = None;
    decision_suggestion_guard_enabled = None;
    decision_suggestion_guard_threshold = None;
    general = default_general_plugin_config;
    security = default_security_plugin_config;
  }

module Config_codec = struct
  type t = {
    max_diff_lines : int;
       [@default 5000]
       [@jsonschema.description
         "Maximum added plus removed lines to review, excluding context; larger changes are skipped (raise for whole \
          folders)."]
    max_files : int;
       [@default 50] [@jsonschema.description "Maximum number of files to review (raise for whole-folder reviews)."]
    max_tokens_per_review : int; [@default 100000] [@jsonschema.description "Token budget hint for the review agent."]
    model : string option;
       [@option]
       [@jsonschema.description
         "Explicit model ID override for the general deep reviewer. When absent, deep_reviewer_model_tier decides."]
    ignored_paths : string list;
       [@default []] [@jsonschema.description "Glob patterns (\\* wildcard) for files to exclude from review."]
    ignored_file_regexes : string list;
       [@default []]
       [@jsonschema.description
         "Regular expressions matched against repository-relative file paths to exclude from review."]
    ignore_generated_files : bool;
       [@default true]
       [@jsonschema.description
         "Exclude conservatively detected generated files before file and line limits are enforced. Set false to \
          review generated artifacts."]
    ignored_authors : string list;
       [@default []] [@jsonschema.description "Authors whose changes are skipped (webhook mode)."]
    allowed_bots : string list;
       [@default []]
       [@jsonschema.description
         "Bot logins (e.g. \"renovate[bot]\") exempt from the default skip of senders ending in [bot] (webhook mode). \
          ignored_authors still applies."]
    auto_review_pr_open : bool; [@default false] [@jsonschema.description "Review PRs on open/reopen (webhook mode)."]
    auto_review_pr_sync : bool; [@default false] [@jsonschema.description "Review PRs on new commits (webhook mode)."]
    review_pushes_to_develop : bool;
       [@default false] [@jsonschema.description "Review pushes to develop (webhook mode)."]
    auto_review_on_comment : bool;
       [@default false] [@jsonschema.description "Review on a REVIEW comment (webhook mode)."]
    review_draft_prs : bool;
       [@default false] [@jsonschema.description "Include draft PRs in auto-review (webhook mode)."]
    system_prompt_override : string option;
       [@option] [@jsonschema.description "Replace the default general review system prompt entirely."]
    slack_channel : string option;
       [@option] [@jsonschema.description "Slack channel for push review notifications (webhook mode)."]
    show_review_cost : bool; [@default false] [@jsonschema.description "Append a cost summary footer to the review."]
    debug_artifacts : bool;
       [@default false]
       [@jsonschema.description
         "Write raw agent output dumps when structured output cannot be parsed. Sensitive and off by default."]
    review_plugins : review_plugins_config;
       [@default default_review_plugins_config] [@jsonschema.description "Per-plugin configuration."]
  }
  [@@deriving json, jsonschema]
end

type config = Config_codec.t = {
  max_diff_lines : int;
  max_files : int;
  max_tokens_per_review : int;
  model : string option;
  ignored_paths : string list;
  ignored_file_regexes : string list;
  ignore_generated_files : bool;
  ignored_authors : string list;
  allowed_bots : string list;
  auto_review_pr_open : bool;
  auto_review_pr_sync : bool;
  review_pushes_to_develop : bool;
  auto_review_on_comment : bool;
  review_draft_prs : bool;
  system_prompt_override : string option;
  slack_channel : string option;
  show_review_cost : bool;
  debug_artifacts : bool;
  review_plugins : review_plugins_config;
}

let config_to_json = Config_codec.to_json
let config_jsonschema = Strict_schema.make Config_codec.t_jsonschema

(* ponytail: this deliberately uses a small set of representative paths rather
   than attempting regex-language equivalence; expand the probes if a bypass
   is found before introducing a regex AST dependency. *)
let ignored_file_regex_probe_paths = [ "a"; "a/b"; "src/main.ml"; "src/security.ml"; ".github/workflows/review.yml" ]

let regex_matches_all_probe_paths regex = List.for_all (Re2.matches regex) ignored_file_regex_probe_paths

let validate_probability_threshold ~json ~name threshold =
  match Decision_model.is_probability threshold with
  | true -> ()
  | false -> Jsonkit.of_json_error ~json (Printf.sprintf "%s must be between 0 and 1 (got %.4f)" name threshold)

let validate_ignored_file_regex ~json pattern =
  match Re2.create pattern with
  | Error _ -> Jsonkit.of_json_error ~json (Printf.sprintf "invalid ignored_file_regexes regular expression %S" pattern)
  | Ok regex when regex_matches_all_probe_paths regex ->
    Jsonkit.of_json_error ~json
      (Printf.sprintf
         "ignored_file_regexes regular expression %S matches every path probe; narrow it or use ignored_paths for \
          explicit exclusions"
         pattern)
  | Ok _ -> ()

let config_of_json (json : Yojson.Basic.t) : config =
  let config = Config_codec.of_json json in
  let plugins = config.review_plugins in
  List.iter (validate_ignored_file_regex ~json) config.ignored_file_regexes;
  List.iter
    (fun (name, threshold) -> Stdlib.Option.iter (validate_probability_threshold ~json ~name) threshold)
    [
      "decision_triage_threshold", plugins.security.decision_triage_threshold;
      "decision_grouping_threshold", plugins.security.decision_grouping_threshold;
      "decision_suggestion_guard_threshold", plugins.decision_suggestion_guard_threshold;
      "decision_build_claim_guard_threshold", plugins.decision_build_claim_guard_threshold;
    ];
  config

let config_help_json () = Yojson.Basic.pretty_to_string config_jsonschema

type app_installation_cfg = {
  installation_id : string;
  client_id : string;
  pem : string;
}
[@@deriving json]

type repo_auth =
  | GH_token of string
  | AppInstallation of app_installation_cfg
[@@deriving json]

(** [repo_config] uses manual serialization to handle the legacy [gh_token]
    field. Old config files may use [{"gh_token": "tok"}] instead of the
    current [{"auth": ["GH_token", "tok"]}] format. This adapter logic makes
    both formats work. Manual JSON is required here because the legacy format
    has a different structure — PRD rule "no manual JSON unless impossible". *)
type repo_config = {
  url : string;
  auth : repo_auth option;
  gh_hook_secret : string option;
}

(** Normalize legacy [gh_token] field into [auth] variant representation. *)
let normalize_repo_config_json (json : Yojson.Basic.t) : Yojson.Basic.t =
  match json with
  | `Assoc fields ->
    `Assoc
      (List.map
         (fun (k, v) ->
           match k with
           | "gh_token" -> "auth", `List [ `String "GH_token"; v ]
           | _ -> k, v)
         fields)
  | _ -> json

let cons_opt_field name to_json opt fields =
  match opt with
  | Some v -> (name, to_json v) :: fields
  | None -> fields

let repo_config_to_json (rc : repo_config) : Yojson.Basic.t =
  let fields = [ "url", `String rc.url ] in
  let fields = cons_opt_field "auth" repo_auth_to_json rc.auth fields in
  let fields = cons_opt_field "gh_hook_secret" string_to_json rc.gh_hook_secret fields in
  `Assoc (List.rev fields)

let nullable_field name parse fields =
  match List.assoc_opt name fields with
  | Some `Null | None -> None
  | Some v -> Some (parse v)

let repo_config_of_json (json : Yojson.Basic.t) : repo_config =
  let json = normalize_repo_config_json json in
  match json with
  | `Assoc fields ->
    let url =
      match List.assoc_opt "url" fields with
      | Some (`String s) -> s
      | _ -> Jsonkit.of_json_error ~json "expected field \"url\""
    in
    let auth = nullable_field "auth" repo_auth_of_json fields in
    let gh_hook_secret = nullable_field "gh_hook_secret" string_of_json fields in
    { url; auth; gh_hook_secret }
  | _ -> Jsonkit.of_json_error ~json "expected a JSON object"

type secrets = {
  repos : repo_config list;
  anthropic_api_key : string option; [@json.option]
  openrouter_api_key : string option; [@json.option]
  openrouter_decisions_api_key : string option; [@json.option]
  slack_access_token : string option; [@json.option]
}
[@@deriving json]
