(** Configuration types for Reviewotron: per-repo settings, auth, and secrets. *)

(** {2 Security pipeline enumerations} *)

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

(** Exhaustive, so adding a variant forces an update. *)
val vuln_class_equal : vuln_class -> vuln_class -> bool

val vuln_class_to_string : vuln_class -> string
val vuln_class_to_json : vuln_class -> Yojson.Basic.t
val vuln_class_of_json : Yojson.Basic.t -> vuln_class

(** All supported vulnerability classes. *)
val all_vuln_classes : vuln_class list

(** Confidence level for triage signals and analysis findings. *)
type confidence =
  | High
  | Medium
  | Low

(** All supported confidence levels. *)
val all_confidences : confidence list

(** Numeric rank for confidence levels — higher means more confident. *)
val confidence_rank : confidence -> int

val confidence_to_string : confidence -> string
val confidence_to_json : confidence -> Yojson.Basic.t
val confidence_of_json : Yojson.Basic.t -> confidence

(** How the decision model takes part in security triage. *)
type decision_triage_mode =
  | Off
  | Route  (** Replace primary triage, falling back to it when the decision model is unavailable or skips a file. *)
  | Gate  (** Run primary triage, then require decision-model support before each class analysis. *)

(** Config spelling: ["off"], ["route"] or ["gate"]. *)
val decision_triage_mode_to_string : decision_triage_mode -> string

(** Model performance tier for per-agent configuration in plugin settings.
    Structurally identical to {!Agent_runner.model_tier} but defined
    separately to avoid coupling config types to the agent runner. *)
type model_tier =
  | Fast
  | Standard
  | Strong

val model_tier_to_string : model_tier -> string
val model_tier_to_json : model_tier -> Yojson.Basic.t
val model_tier_of_json : Yojson.Basic.t -> model_tier

(** Reasoning-effort levels shared by the configured providers. *)
module Effort : sig
  type t =
    | Low
    | Medium
    | High
    | Xhigh

  val to_string : t -> string
  val to_json : t -> Yojson.Basic.t
  val of_json : Yojson.Basic.t -> t
end

(** {2 Plugin configuration} *)

(** Configuration for the general review plugin. *)
type general_plugin_config = {
  enabled : bool;
  system_prompt_override : string option;
  scout_enabled : bool;
  scout_model_tier : model_tier;
  deep_reviewer_model_tier : model_tier;
  max_leads : int;
  scout_effort : Effort.t option;
  deep_reviewer_effort : Effort.t option;
  validator_effort : Effort.t option;
}

val general_plugin_config_to_json : general_plugin_config -> Yojson.Basic.t
val general_plugin_config_of_json : Yojson.Basic.t -> general_plugin_config
val default_general_plugin_config : general_plugin_config

(** Configuration for the security review plugin. *)
type security_plugin_config = {
  enabled : bool;
  vuln_classes : vuln_class list;
  always_analyze_vuln_classes : vuln_class list;
  triage_model_tier : model_tier;
  analysis_model_tier : model_tier;
  analysis_effort : Effort.t option;
  validator_model_tier : model_tier;
  validator_effort : Effort.t option;
  confidence_threshold : confidence;
  decision_triage : decision_triage_mode option;
    (** [None] follows the provider default; see {!Decision_client.triage_mode}. *)
  decision_triage_threshold : float option;
    (** Applies to the active [decision_triage] mode. [None] uses the decision model's calibrated value for it. *)
  decision_validator_cascade_enabled : bool option;
    (** This and the other [decision_*_enabled] fields: [None] follows the provider default; see
        {!Decision_client.enabled}. *)
  decision_grouping_enabled : bool option;
  decision_grouping_threshold : float option;
  memory_max_tokens : int;
  metrics_artifacts : bool;
  debug_artifacts : bool;
}

val security_plugin_config_to_json : security_plugin_config -> Yojson.Basic.t
val security_plugin_config_of_json : Yojson.Basic.t -> security_plugin_config
val default_security_plugin_config : security_plugin_config

(** Aggregated review plugin configuration. *)
type review_plugins_config = {
  decision_model : Decision_model.t;  (** Defaults to {!Decision_model.Gpt_6_luna}. *)
  decision_build_claim_guard_enabled : bool option;
  decision_build_claim_guard_threshold : float option;
  decision_suggestion_guard_enabled : bool option;
  decision_suggestion_guard_threshold : float option;
  general : general_plugin_config;
  security : security_plugin_config;
}

val review_plugins_config_to_json : review_plugins_config -> Yojson.Basic.t
val review_plugins_config_of_json : Yojson.Basic.t -> review_plugins_config
val default_review_plugins_config : review_plugins_config

(** {2 Core configuration} *)

type config = {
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
[@@deriving json]

(** Pretty-printed JSON Schema for the review configuration, with per-field
    descriptions and enum domains. Printed by the [config-help] command so an
    agent can discover which knobs exist and what they accept before choosing
    custom values to pass via [--config]. *)
val config_help_json : unit -> string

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

type repo_config = {
  url : string;
  auth : repo_auth option;
  gh_hook_secret : string option;
}

val repo_config_to_json : repo_config -> Yojson.Basic.t
val repo_config_of_json : Yojson.Basic.t -> repo_config

type secrets = {
  repos : repo_config list;
  anthropic_api_key : string option;
  openrouter_api_key : string option;
  openrouter_decisions_api_key : string option;  (** Used only for decisions; falls back to [openrouter_api_key]. *)
  slack_access_token : string option;
}
[@@deriving json]
