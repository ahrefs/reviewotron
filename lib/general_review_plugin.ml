open Devkit

let log = Log.from "general_review_plugin"

let log_context_prefix = function
  | None -> ""
  | Some context -> context ^ " "

let record_prevalidation recorder evidence =
  match recorder with
  | Some record -> record evidence
  | None -> ()

let build_agent_config ~effort ~system_prompt : Agent_runner.agent_config =
  {
    name = "general_review";
    system_prompt;
    model_tier = Standard;
    output_schema = Review_types.review_output_jsonschema;
    max_steps = 1;
    thinking_budget = None;
    effort;
  }

type review_outcome =
  | Completed of Review_types.review_output
  | Validation_failed of {
      review : Review_types.review_output;
      candidates_withheld : int;
      reason : string;
    }
  | Failed of string

let low_value_inline (f : Review_types.finding) =
  match f.severity, f.category with
  | Praise, _ | Nitpick, _ | _, Style | _, Naming | _, Documentation -> true
  | (Critical | Warning | Suggestion | Other _), (Bug | Security | Performance | Logic | Error_handling | Other _) ->
    false

let has_required_grounding (f : Review_types.finding) =
  let non_empty s = String.length (String.trim s) > 0 in
  non_empty f.message && non_empty f.failure_scenario && non_empty f.evidence_snippet && non_empty f.why_now

let security_category (f : Review_types.finding) =
  match f.category with
  | Security -> true
  | Bug | Performance | Style | Logic | Error_handling | Naming | Documentation | Other _ -> false

(* Convert a config model tier to the agent runner's model tier type.  These
   types are structurally identical but defined in separate modules to avoid a
   circular dependency (mirrors {!Security_review_plugin.agent_model_tier}). *)
let agent_model_tier : Config_types.model_tier -> Agent_runner.model_tier = function
  | Fast -> Fast
  | Standard -> Standard
  | Strong -> Strong

let should_validate_candidate ~security_covered_elsewhere (f : Review_types.finding) =
  (not (security_covered_elsewhere && security_category f))
  && (not (low_value_inline f))
  && Config_types.confidence_rank f.confidence >= Config_types.confidence_rank Medium
  && has_required_grounding f

let filter_candidates ?log_context ~security_covered_elsewhere findings =
  let log_prefix = log_context_prefix log_context in
  List.filter
    (fun (f : Review_types.finding) ->
      let keep = should_validate_candidate ~security_covered_elsewhere f in
      if not keep then
        log#info "%sgeneral review: dropped candidate before validation at %s:%d (%s/%s confidence=%s)" log_prefix
          f.path f.line
          (Review_types.severity_to_string f.severity)
          (Review_types.finding_category_to_string f.category)
          (Review_types.confidence_to_string f.confidence);
      keep)
    findings

module Make (AI : Api.Agent_runner) = struct
  let name = "general"

  let run_stage ~stage f =
    Lwt.catch f (function
      | Lwt.Canceled -> Lwt.fail Lwt.Canceled
      | exn -> Lwt.fail (Failure (Printf.sprintf "stage %s raised: %s" stage (Exn.str exn))))

  let run_agent ~config f = run_stage ~stage:(Printf.sprintf "agent %s" config.Agent_runner.name) f

  let confirmed_findings_by_candidate_id ?log_context candidate_findings (output : Review_types.validator_output) =
    let log_prefix = log_context_prefix log_context in
    let n_candidates = List.length candidate_findings in
    let n_results = List.length output.results in
    match Int.equal n_candidates n_results with
    | false -> Error (Printf.sprintf "general validator returned %d results for %d candidates" n_results n_candidates)
    | true ->
      let by_id = Hashtbl.create n_results in
      let index_result (vf : Review_types.validated_finding) =
        match Hashtbl.find_opt by_id vf.candidate_id with
        | Some _ ->
          Error (Printf.sprintf "general validator returned duplicate result for candidate_id %d" vf.candidate_id)
        | None ->
          Hashtbl.replace by_id vf.candidate_id vf;
          Ok ()
      in
      let rec index_results = function
        | [] -> Ok ()
        | (vf : Review_types.validated_finding) :: rest ->
        match index_result vf with
        | Error _ as e -> e
        | Ok () -> index_results rest
      in
      (match index_results output.results with
      | Error _ as e -> e
      | Ok () ->
        let validator_decision index =
          match Hashtbl.find_opt by_id index with
          | None -> Error (Printf.sprintf "general validator omitted result for candidate_id %d" index)
          | Some vf -> Ok vf
        in
        let rec collect index acc = function
          | [] -> Ok (List.rev acc)
          | candidate :: rest ->
          match validator_decision index with
          | Error _ as e -> e
          | Ok vf ->
          match vf.verdict with
          | Confirmed -> collect (index + 1) (candidate :: acc) rest
          | Rejected ->
            log#info "%sgeneral validator rejected candidate %d at %s:%d: %s" log_prefix index vf.finding.path
              vf.finding.line vf.evidence_notes;
            collect (index + 1) acc rest
        in
        collect 0 [] candidate_findings)

  let run_validator ~ctx ~repo_url ~effort ~diff_text ~candidate_findings ?debug_dir ?log_context
    ?record_prevalidation:recorder () =
    let log_prefix = log_context_prefix log_context in
    let validator_config = General_validator_agent.config ~effort in
    let candidate_json = List.map Review_types.finding_to_json candidate_findings in
    let record_call ~costs verdicts =
      record_prevalidation recorder
        (Prevalidation.call ~plugin:name ~validator:"general_validator" ~attempt:"1" ~candidates:candidate_json
           ~verdicts ~costs)
    in
    match candidate_findings with
    | [] -> Lwt.return (Ok [], [])
    | _ :: _ ->
      let input = General_validator_agent.build_input ~diff_text ~candidate_findings () in
      let%lwt result =
        run_agent ~config:validator_config (fun () ->
          AI.run ~ctx ~repo_url ?debug_dir ?log_context ~config:validator_config ~input ())
      in
      (match result with
      | Error msg ->
        log#error "%sgeneral validator failed: %s" log_prefix msg;
        record_call ~costs:[] [];
        Lwt.return (Error (Printf.sprintf "general validator failed: %s" msg), [])
      | Ok agent_result ->
        let cost =
          Cost_tracking.of_agent_result ?log_context ~agent_name:"general_validator" ~files_fetched:0 agent_result
        in
        (match Review_types.validator_output_of_json agent_result.output with
        | exception exn ->
          let msg = Printf.sprintf "failed to parse general validator output: %s" (Exn.str exn) in
          log#error "%s%s" log_prefix msg;
          record_call ~costs:[ cost ] [];
          Lwt.return (Error msg, [ cost ])
        | output ->
        match confirmed_findings_by_candidate_id ?log_context candidate_findings output with
        | Ok confirmed ->
          let verdicts =
            List.map
              (fun (finding : Review_types.validated_finding) ->
                let verdict =
                  match finding.verdict with
                  | Confirmed -> Prevalidation.Confirmed
                  | Rejected -> Prevalidation.Rejected
                in
                finding.candidate_id, verdict)
              output.results
          in
          record_call ~costs:[ cost ] verdicts;
          Lwt.return (Ok confirmed, [ cost ])
        | Error msg ->
          log#error "%s%s" log_prefix msg;
          record_call ~costs:[ cost ] [];
          Lwt.return (Error msg, [ cost ])))

  (* Downstream tail shared by the legacy single-pass path and the deep
     reviewer path: filter the review's findings to validation candidates, run
     the (unchanged) general validator, and fold its verdicts back in.
     [prior_costs] are prepended so the caller's upstream costs (the review or
     scout+deep costs) lead the returned list. *)
  let validate_review ~ctx ~repo_url ~validator_effort ~security_covered_elsewhere ~diff_text
    ~(review : Review_types.review_output) ~prior_costs ?debug_dir ?log_context ?record_prevalidation:recorder () =
    let log_prefix = log_context_prefix log_context in
    let counts = Hashtbl.create 8 in
    List.iter
      (fun (f : Review_types.finding) ->
        let key = Review_types.finding_category_to_string f.category in
        let n = try Hashtbl.find counts key with Not_found -> 0 in
        Hashtbl.replace counts key (n + 1))
      review.findings;
    let dist =
      Hashtbl.fold (fun k v acc -> (k, v) :: acc) counts []
      |> List.sort (fun (a, _) (b, _) -> String.compare a b)
      |> List.map (fun (k, v) -> Printf.sprintf "%s=%d" k v)
      |> String.concat " "
    in
    log#info "%sreview agent: %d findings (%s), summary length %d" log_prefix (List.length review.findings) dist
      (String.length review.summary);
    let candidates = filter_candidates ?log_context ~security_covered_elsewhere review.findings in
    record_prevalidation recorder
      (Prevalidation.snapshot ~plugin:name ~candidates:(List.map Review_types.finding_to_json candidates));
    let%lwt confirmed, validator_costs =
      run_validator ~ctx ~repo_url ~effort:validator_effort ~diff_text ~candidate_findings:candidates ?debug_dir
        ?log_context ?record_prevalidation:recorder ()
    in
    match confirmed with
    | Error reason ->
      let candidates_withheld = List.length candidates in
      log#error "%sgeneral validator unavailable; withholding %d unvalidated candidate(s): %s" log_prefix
        candidates_withheld reason;
      Lwt.return (Validation_failed { review; candidates_withheld; reason }, prior_costs @ validator_costs)
    | Ok confirmed ->
      log#info "%sgeneral validator: %d/%d candidates confirmed" log_prefix (List.length confirmed)
        (List.length candidates);
      Lwt.return (Completed { review with findings = confirmed }, prior_costs @ validator_costs)

  (* Legacy single-pass review: one full-context agent call, then validation.
     Preserved verbatim as the [scout_enabled = false] rollback path. *)
  let run_single_pass ~ctx ~repo_url ~(config : Config_types.config) ~diff_text ~metadata ?debug_dir ?log_context
    ?record_prevalidation () =
    let security_covered_elsewhere = config.review_plugins.security.enabled in
    let system = Review_prompt.system_prompt ?override:config.system_prompt_override ~security_covered_elsewhere () in
    let Review_plugin.{ change_title; change_description; file_contents; _ } = metadata in
    let input = Review_prompt.build_user_message ~diff:diff_text ~change_title ~change_description ~file_contents () in
    let agent_config =
      build_agent_config ~effort:config.review_plugins.general.deep_reviewer_effort ~system_prompt:system
    in
    let%lwt result =
      run_agent ~config:agent_config (fun () ->
        AI.run ~ctx ~repo_url ?model_id:config.model ?debug_dir ?log_context ~config:agent_config ~input ())
    in
    match result with
    | Error msg -> Lwt.return (Failed msg, [])
    | Ok agent_result ->
      let cost =
        Cost_tracking.of_agent_result ?log_context ~agent_name:"general_review" ~files_fetched:0 agent_result
      in
      (match Review_types.review_output_of_json agent_result.output with
      | exception exn ->
        Lwt.return (Failed (Printf.sprintf "failed to parse general review output: %s" (Exn.str exn)), [ cost ])
      | review ->
        validate_review ~ctx ~repo_url ~validator_effort:config.review_plugins.general.validator_effort
          ~security_covered_elsewhere ~diff_text ~review ~prior_costs:[ cost ] ?debug_dir ?log_context
          ?record_prevalidation ())

  (* Scout stage: emit capped investigation leads.  No [model_id] override —
     the scout always follows its configured tier. *)
  let run_scout ~ctx ~repo_url ~(general_cfg : Config_types.general_plugin_config) ~security_covered_elsewhere
    ~diff_text ~change_title ~change_description ?debug_dir ?log_context () =
    let config =
      General_scout_agent.config
        ~model_tier:(agent_model_tier general_cfg.scout_model_tier)
        ~effort:general_cfg.scout_effort ~security_covered_elsewhere
    in
    let input = General_scout_agent.build_input ~diff_text ~change_title ~change_description () in
    let%lwt result = run_agent ~config (fun () -> AI.run ~ctx ~repo_url ?debug_dir ?log_context ~config ~input ()) in
    match result with
    | Error _ as e -> Lwt.return (e, [])
    | Ok agent_result ->
      let cost = Cost_tracking.of_agent_result ?log_context ~agent_name:"general_scout" ~files_fetched:0 agent_result in
      (match Review_types.scout_output_of_json agent_result.output with
      | exception exn ->
        Lwt.return (Error (Printf.sprintf "failed to parse general scout output: %s" (Exn.str exn)), [ cost ])
      | scout -> Lwt.return (Ok scout, [ cost ]))

  (* Deep review stage: verify all leads in one batched call, emitting the same
     [review_output] the legacy path produces. *)
  let run_deep_review ~ctx ~repo_url ~(config : Config_types.config) ~(general_cfg : Config_types.general_plugin_config)
    ~leads ~diff_text ~metadata ?debug_dir ?log_context () =
    let Review_plugin.{ change_title; change_description; file_contents; _ } = metadata in
    let agent_config =
      General_deep_reviewer_agent.config
        ~model_tier:(agent_model_tier general_cfg.deep_reviewer_model_tier)
        ~effort:general_cfg.deep_reviewer_effort ~system_prompt_override:config.system_prompt_override
    in
    let input =
      General_deep_reviewer_agent.build_input ~leads ~diff_text ~change_title ~change_description ~file_contents ()
    in
    let%lwt result =
      run_agent ~config:agent_config (fun () ->
        AI.run ~ctx ~repo_url ?model_id:config.model ?debug_dir ?log_context ~config:agent_config ~input ())
    in
    match result with
    | Error _ as e -> Lwt.return (e, [])
    | Ok agent_result ->
      let cost =
        Cost_tracking.of_agent_result ?log_context ~agent_name:"general_deep_review" ~files_fetched:0 agent_result
      in
      (match Review_types.review_output_of_json agent_result.output with
      | exception exn ->
        Lwt.return (Error (Printf.sprintf "failed to parse general deep review output: %s" (Exn.str exn)), [ cost ])
      | review -> Lwt.return (Ok review, [ cost ]))

  (* Scout → deep reviewer → validator pipeline.  Costs concatenate
     scout :: deep :: validator-costs. *)
  let run_pipeline ~ctx ~repo_url ~(config : Config_types.config) ~(general_cfg : Config_types.general_plugin_config)
    ~diff_text ~metadata ?debug_dir ?log_context ?record_prevalidation () =
    let log_prefix = log_context_prefix log_context in
    let security_covered_elsewhere = config.review_plugins.security.enabled in
    let Review_plugin.{ change_title; change_description; _ } = metadata in
    let%lwt scout_result, scout_costs =
      run_scout ~ctx ~repo_url ~general_cfg ~security_covered_elsewhere ~diff_text ~change_title ~change_description
        ?debug_dir ?log_context ()
    in
    match scout_result with
    | Error msg -> Lwt.return (Failed msg, scout_costs)
    | Ok scout ->
      let leads = General_scout_agent.cap_leads ?log_context ~max_leads:general_cfg.max_leads scout.leads in
      (match leads with
      | [] ->
        log#info "%sgeneral scout found no leads, skipping deep review" log_prefix;
        Lwt.return
          ( Completed
              Review_types.{ summary = "Scout found no investigation leads."; findings = []; overall_assessment = "" },
            scout_costs )
      | _ :: _ ->
        let%lwt deep_result, deep_costs =
          run_deep_review ~ctx ~repo_url ~config ~general_cfg ~leads ~diff_text ~metadata ?debug_dir ?log_context ()
        in
        (match deep_result with
        | Error msg -> Lwt.return (Failed msg, scout_costs @ deep_costs)
        | Ok review ->
          validate_review ~ctx ~repo_url ~validator_effort:general_cfg.validator_effort ~security_covered_elsewhere
            ~diff_text ~review ~prior_costs:(scout_costs @ deep_costs) ?debug_dir ?log_context ?record_prevalidation ()))

  let run_review ~ctx ~repo_url ~(config : Config_types.config) ~diff_text ~metadata ?debug_dir ?log_context
    ?record_prevalidation () =
    let debug_dir = if config.debug_artifacts then debug_dir else None in
    let general_cfg = config.review_plugins.general in
    run_stage ~stage:"general" (fun () ->
      match general_cfg.scout_enabled with
      | true ->
        run_pipeline ~ctx ~repo_url ~config ~general_cfg ~diff_text ~metadata ?debug_dir ?log_context
          ?record_prevalidation ()
      | false ->
        run_single_pass ~ctx ~repo_url ~config ~diff_text ~metadata ?debug_dir ?log_context ?record_prevalidation ())

  let run ~ctx ~repo_url ~config ~diff:_ ~diff_text ~metadata =
    let%lwt result, costs = run_review ~ctx ~repo_url ~config ~diff_text ~metadata () in
    match result with
    | Completed review -> Lwt.return (review.findings, costs)
    (* [validate_review] already logged the withheld count and reason. *)
    | Validation_failed _ -> Lwt.return ([], costs)
    | Failed msg ->
      log#error "general review plugin failed: %s" msg;
      Lwt.return ([], costs)
end
