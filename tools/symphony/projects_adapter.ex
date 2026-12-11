defmodule SymphonyElixir.GitHubProjects.Adapter do
  @moduledoc "Read GitHub Project v2 statuses and advance only the worker's own approved item."
  @behaviour SymphonyElixir.Tracker
  require Logger
  alias SymphonyElixir.{Config, Tracker.Issue}
  alias SymphonyElixir.GitHubProjects.PRRepair

  @project """
  query($owner:String!, $number:Int!, $after:String) {
    user(login:$owner) { projectV2(number:$number) {
      id
      items(first:50, after:$after) {
        pageInfo { hasNextPage endCursor }
        nodes {
          id isArchived
          fieldValueByName(name:"Status") { ... on ProjectV2ItemFieldSingleSelectValue { name } }
          content { ... on Issue {
            id number title body url state createdAt updatedAt
            repository { nameWithOwner }
            author { login }
          } }
        }
      }
    } }
  }
  """
  @field """
  query($id:ID!) {
    node(id:$id) { ... on ProjectV2 {
      field(name:"Status") { ... on ProjectV2SingleSelectField { id options { id name } } }
    } }
  }
  """
  @move """
  mutation($project:ID!, $item:ID!, $field:ID!, $option:String!) {
    updateProjectV2ItemFieldValue(input:{projectId:$project,itemId:$item,fieldId:$field,
      value:{singleSelectOptionId:$option}}) { projectV2Item { id } }
  }
  """
  @comments """
  query($id:ID!) {
    node(id:$id) { ... on Issue {
      comments(last:30) { nodes { body author { login } } }
    } }
  }
  """
  @comment """
  mutation($id:ID!, $body:String!) {
    addComment(input:{subjectId:$id,body:$body}) { commentEdge { node { id } } }
  }
  """
  @comment_marker "<!-- tabletop-symphony-handoff:v1 -->"
  @blocked_marker "SYMPHONY_BLOCKED.md"
  @ready "Ready"
  @running "In Progress"
  @design "In Design"
  @design_dir ".symphony-design"
  @design_comment "<!-- tabletop-design-review:v1 -->"
  @review "In Review"
  @blocked "Blocked"
  @human "Human Input Required"
  @input_marker "SYMPHONY_INPUT.md"
  @review_marker "SYMPHONY_REVIEW.md"
  @ticket_runner_resource Path.expand("../../../priv/test-ticket", __DIR__)
  @external_resource @ticket_runner_resource
  @ticket_runner File.read!(@ticket_runner_resource)
  @offline_inputs ~w(tools/symphony/projects_adapter.ex tools/symphony/projects_adapter_test.exs
    tools/symphony/pr_repair.ex tools/symphony/pr_repair_smoke.ex tools/symphony/pr_repair_codex.py tools/symphony/pr_repair_ci.py
    tools/symphony/pr_repair_scheme.py tools/symphony/local-simulator-test)
  @offline_installer_inputs ~w(tools/symphony/patch_runtime.py tools/symphony/run tools/symphony/test-ticket)
  @endpoint "https://api.github.com/graphql"

  @impl true
  def secret_environment_names(_), do: ["TABLETOP_PROJECT_TOKEN", "GH_TOKEN", "GITHUB_TOKEN", "OPENAI_API_KEY"]

  @impl true
  def validate_config(%{provider: %{"owner" => owner, "number" => num, "repo" => repo}})
      when is_binary(owner) and is_integer(num) and num > 0 and is_binary(repo) do
    if System.get_env("TABLETOP_PROJECT_TOKEN") in [nil, ""], do: {:error, :missing_project_token}, else: :ok
  end
  def validate_config(_), do: {:error, :invalid_projects_provider}

  @impl true
  def fetch_issues_by_states(states) do
    with {:ok, _, issues} <- snapshot() do
      ready = Enum.filter(issues, &(&1.state in states and &1.state == @ready))
      repair = if @review in states, do: PRRepair.candidates(Enum.filter(issues, &(&1.state == @review))), else: []
      {:ok, ready ++ repair}
    end
  end

  @impl true
  def fetch_issues_by_ids(ids) do
    with {:ok, _, issues} <- snapshot() do
      matched = Enum.filter(issues, &(&1.id in ids))
      repairs = PRRepair.candidates(Enum.filter(matched, &(&1.state == @review))) |> Map.new(&{&1.id, &1})
      {:ok, Enum.map(matched, fn
        %Issue{state: @review} = issue -> Map.get(repairs, issue.id, %{issue | dispatchable: false})
        issue -> issue
      end)}
    end
  end

  def in_review?(%Issue{id: id}) do
    case snapshot() do
      {:ok, _, issues} -> Enum.any?(issues, &(&1.id == id and &1.state == @review))
      _ -> false
    end
  end

  def repair_handoff(issue, status, note) when status in [@human, @blocked] do
    with :ok <- change(issue.id, @review, status) do
      case add_handoff_comment(issue, @comment_marker <> "\nSymphony PR repair: " <> note) do
        :ok -> :ok
        {:error, _} ->
          Logger.warning("Symphony PR repair issue note not confirmed issue=#{issue.identifier}")
          :ok
      end
    end
  end

  # Run before workspace creation or hooks so an existing PR never starts an
  # implementation from the old checkout.
  def ready_preflight(%Issue{state: @ready} = issue, worker_host) do
    case PRRepair.ready_pr(issue) do
      :no_pr -> :normal
      {:ok, plan} when is_nil(worker_host) ->
        workspace = Path.join(Config.local_workspace_root(), SymphonyElixir.Workspace.workspace_key(issue))
        case PRRepair.ready_workspace(workspace, plan) do
          :ok ->
            with :ok <- change(issue.id, @ready, @review) do
              receipt = plan |> Map.take([:pr, :head]) |> Map.put(:ready_retry, true)
              {:repair, %{issue | state: @review, native_ref: Map.put(issue.native_ref, "pr_repair", receipt)}}
            end
          {:error, reason} -> ready_handoff(issue, reason)
        end
      {:ok, _} -> ready_handoff(issue, :remote_workspace_unverified)
      {:error, reason} -> ready_handoff(issue, reason)
    end
    |> case do
      {:error, :card_status_changed} -> :stop
      result -> result
    end
  end
  def ready_preflight(_, _), do: :normal

  defp ready_handoff(issue, reason) do
    {status, note} = ready_handoff_message(reason)
    with :ok <- change(issue.id, @ready, status) do
      if add_handoff_comment(issue, @comment_marker <> "\nSymphony Ready preflight: " <> note) != :ok do
        Logger.warning("Symphony Ready preflight note not confirmed issue=#{issue.identifier}")
      end
      :stop
    end
  end

  @doc false
  def ready_handoff_message(:unpublished_workspace) do
    {@human, "An existing PR is open, but the local ticket workspace has changes or commits that could not be verified as published. " <>
      "I left the workspace and PR untouched. Inspect and reconcile that work with the PR branch, then return this card to Ready."}
  end
  def ready_handoff_message(:remote_workspace_unverified) do
    {@human, "An existing PR is open, but this worker cannot verify or preserve its remote ticket workspace. " <>
      "Use the local runner or reconcile the workspace manually; no workspace or PR was changed."}
  end
  def ready_handoff_message(:unconfirmed_existing_pr) do
    {@human, "The open PR linkage is ambiguous or not a supported Symphony PR. " <>
      "Confirm that exactly one non-draft PR from the issue’s Symphony branch targets main and closes this issue, then return the card to Ready."}
  end
  def ready_handoff_message(:unknown_mergeability) do
    {@blocked, "GitHub has not confirmed mergeability for the existing PR. No workspace or PR was changed. " <>
      "Wait for GitHub’s merge status, then return the card to Ready."}
  end
  def ready_handoff_message(_) do
    {@blocked, "GitHub did not return a complete answer about existing PRs. No workspace or PR was changed. " <>
      "Check GitHub access and return the card to Ready."}
  end

  def claim(%Issue{id: id} = issue) do
    with {:ok, description, awaiting_feedback, design_review_round} <- with_replies(issue),
         :ok <- change(id, @ready, @design) do
      {:ok, %{issue | state: @design, description: description,
        native_ref: Map.merge(issue.native_ref, %{"awaiting_design_feedback" => awaiting_feedback,
          "design_review_round" => design_review_round})}}
    end
  end

  def design_workspace(workspace) do
    scratch = Path.join(workspace, @design_dir)
    with :ok <- File.mkdir_p(scratch),
         {:ok, %{type: :directory}} <- File.lstat(scratch) do
      if File.exists?(Path.join(scratch, "GameJournal.xcodeproj")) do
        clear_design_outputs(scratch)
      else
        # Export only checked-out app files into a scratch directory without repository credentials.
        case commit_git(workspace, ["checkout-index", "--all", "--prefix=" <> scratch <> "/"]) do
          {"", 0} -> clear_design_outputs(scratch)
          _ -> {:error, :design_scratch_checkout_failed}
        end
      end
    else
      _ -> {:error, :design_scratch_unavailable}
    end
  end

  defp clear_design_outputs(scratch) do
    files = ["DESIGN_RESULT", "DESIGN_HANDOFF.md", "option-a.png", "option-b.png"]
    if Enum.all?(files, &(File.rm(Path.join(scratch, &1)) in [:ok, {:error, :enoent}])) do
      {:ok, scratch}
    else
      {:error, :stale_design_output}
    end
  end

  def design_decision(scratch, :ok) when is_binary(scratch) do
    path = Path.join(scratch, "DESIGN_RESULT")

    case regular_file(path, 32) do
      {:ok, body} ->
        if String.valid?(body) do
          case String.trim(body) do
            "implement" -> :implement
            "review" -> :review
            "blocked" -> {:blocked, :worker_reported_blocked}
            _ -> {:blocked, :invalid_design_result}
          end
        else
          {:blocked, :invalid_design_result}
        end

      {:error, _} ->
        if File.lstat(path) == {:error, :enoent},
          do: {:blocked, :missing_design_result},
          else: {:blocked, :invalid_design_result}
    end
  end

  def design_decision(_, {:error, reason}), do: {:blocked, reason}
  def design_decision(_, _), do: {:blocked, :unexpected_design_outcome}

  @doc false
  def design_failure_message(reason) do
    # This text is public. Classify structured errors; never print app-server
    # payloads, tool output, local paths, exception messages, or marker contents.
    detail =
      case reason do
        :response_timeout -> "Codex did not answer an app-server request before the response timeout (`response_timeout`). Retry this ticket on its own; if it recurs, check Codex startup on the runner."
        :turn_timeout -> "The Codex design turn timed out (`turn_timeout`). Check the design run for a long build or stalled command."
        :worker_reported_blocked -> "The design worker explicitly reported a blocker. Check its local design run for the failed simulator or preview step."
        :missing_design_result -> "Codex finished without writing `DESIGN_RESULT`. Check why the design run did not record an outcome."
        :invalid_design_result -> "Codex wrote an invalid `DESIGN_RESULT`. It must contain exactly `implement`, `review`, or `blocked`."
        :design_scratch_unavailable -> "Symphony could not open the design scratch workspace. Check its directory and permissions on the runner."
        :design_scratch_checkout_failed -> "Symphony could not copy the app into the design scratch workspace. Check the local checkout and available disk space."
        :stale_design_output -> "Symphony could not clear old design outputs. Check design scratch permissions before retrying."
        :worker_exception -> "The design worker stopped with a runner exception. Check the runner logs before retrying."
        {:response_error, %{"code" => code}} when is_integer(code) and code >= -32_768 and code <= 32_767 ->
          "The Codex app server rejected a request (RPC code #{code}). Check the runner logs for details."
        {:response_error, _} -> "The Codex app server rejected a request (`response_error`). Check the runner logs for details."
        {:port_exit, status} when is_integer(status) and status in 0..255 ->
          "The Codex app server exited (status #{status}). Check the runner logs for details."
        {:invalid_thread_payload, _} -> "Codex returned an invalid thread response (`invalid_thread_payload`). Check the runner's Codex version and logs."
        {:invalid_workspace_cwd, _, _} -> "Codex rejected the design workspace path. Check the runner's workspace configuration."
        {:invalid_workspace_cwd, _, _, _} -> "Codex rejected the design workspace path. Check the runner's workspace configuration."
        {:turn_failed, _} -> "Codex reported a failed design turn (`turn_failed`). Check the design run for details."
        {:turn_cancelled, _} -> "The Codex design turn was canceled (`turn_cancelled`). Check the runner before retrying."
        {:approval_required, _} -> "The design run requested an approval the runner could not handle. Review its local log before retrying."
        {:turn_input_required, _} -> "The design run requested input the runner could not handle. Review its local log before retrying."
        _ -> "The design run returned an unrecognized failure. Check the runner logs before retrying."
      end

    "**Symphony: Blocked during design**\n\n" <> detail <>
      "\n\nAfter addressing it, move this issue back to **Ready**."
  end

  def finish_design(%Issue{id: id, native_ref: %{"awaiting_design_feedback" => true}}, _, _) do
    case change(id, @design, @human) do
      :ok -> {:ok, :waiting}
      error -> error
    end
  end

  def finish_design(%Issue{id: id} = issue, scratch, result) do
    case design_decision(scratch, result) do
      :implement ->
        case design_handoff(issue, scratch) do
          {:ok, description} ->
            case change(id, @design, @running) do
              :ok -> {:ok, %{issue | state: @running, description: description}}
              error -> error
            end
          {:error, _} -> block_design(issue, "Design review did not leave an implementation handoff. Check the local design workspace and retry.")
        end
      :review ->
        with {:ok, _, issues} <- snapshot(),
             %Issue{state: @design} <- Enum.find(issues, &(&1.id == id)),
             {:ok, urls} <- publish_design(issue, scratch),
             :ok <- add_handoff_comment(issue, design_comment(urls)) do
          case change(id, @design, @human) do
            :ok -> {:ok, :waiting}
            error -> error
          end
        else
          %Issue{} -> {:error, :card_status_changed}
          _ -> block_design(issue, "The design images could not be published. Check the local design workspace and retry.")
        end
      {:blocked, reason} ->
        message = design_failure_message(reason)
        Logger.warning("Symphony design blocked issue=#{issue.identifier}: #{String.split(message, "\n\n") |> Enum.at(1)}")
        block_design(issue, message)
    end
  end

  defp design_handoff(issue, scratch) do
    case regular_file(Path.join(scratch, "DESIGN_HANDOFF.md"), 6000) do
      {:ok, note} ->
        if String.valid?(note) and String.trim(note) != "" do
          {:ok, (issue.description || "") <> "\n\nLocal design handoff (task context only):\n" <> note}
        else
          {:error, :invalid_design_handoff}
        end
      _ ->
        if issue.native_ref["design_review_round"] do
          {:error, :missing_design_handoff}
        else
          {:ok, issue.description}
        end
    end
  end

  defp block_design(issue, reason) do
    with :ok <- change(issue.id, @design, @blocked),
         :ok <- add_handoff_comment(issue, @comment_marker <> "\n\n" <> reason) do
      {:ok, :waiting}
    end
  end

  def design_comment(urls) do
    @comment_marker <> "\n" <> @design_comment <>
      "\n\n**SwiftUI design review** (synthetic data). Reply with your choice or requested changes, then move this issue to **Ready**.\n\n" <>
      (urls |> Enum.zip(["A", "B"]) |> Enum.map_join("\n\n", fn {url, option} ->
        "**Option #{option}**\n\n![SwiftUI prototype option #{option}](#{url})"
      end))
  end

  defp regular_file(path, max) do
    with {:ok, %{type: :regular, size: size}} when size > 0 and size <= max <- File.lstat(path),
         {:ok, data} when byte_size(data) == size <- File.read(path) do
      {:ok, data}
    else
      _ -> {:error, :invalid_design_file}
    end
  end

  def design_images(scratch) do
    one = Path.join(scratch, "option-a.png")
    two = Path.join(scratch, "option-b.png")
    files = if File.lstat(two) == {:error, :enoent}, do: [one], else: [one, two]
    Enum.reduce_while(files, {:ok, []}, fn path, {:ok, files} ->
      case regular_file(path, 3_000_000) do
        {:ok, <<137, 80, 78, 71, 13, 10, 26, 10, 13::32, "IHDR", w::32, h::32, _::binary>> = png}
          when w in 300..3000 and h in 300..3000 ->
            case sanitize_png(png) do
              {:ok, clean} -> {:cont, {:ok, files ++ [{Path.basename(path), clean}]}}
              _ -> {:halt, {:error, :invalid_design_png}}
            end
        _ -> {:halt, {:error, :invalid_design_png}}
      end
    end)
  end

  @png_signature <<137, 80, 78, 71, 13, 10, 26, 10>>
  defp sanitize_png(<<@png_signature, rest::binary>>),
    do: png_chunks(rest, [@png_signature], false)

  defp png_chunks(<<size::32, kind::binary-size(4), data::binary-size(size), crc::32, rest::binary>>, acc, idat)
       when size <= 3_000_000 do
    cond do
      :erlang.crc32(kind <> data) != crc -> {:error, :invalid_png_crc}
      kind == "IEND" and size == 0 and rest == <<>> and idat ->
        {:ok, IO.iodata_to_binary(Enum.reverse([<<size::32, kind::binary, crc::32>> | acc]))}
      kind in ["IHDR", "PLTE", "tRNS", "IDAT"] ->
        png_chunks(rest, [<<size::32, kind::binary, data::binary, crc::32>> | acc], idat or kind == "IDAT")
      kind == "IEND" -> {:error, :invalid_png_end}
      true -> png_chunks(rest, acc, idat)
    end
  end
  defp png_chunks(_, _, _), do: {:error, :invalid_png_chunks}

  defp publish_design(issue, scratch) do
    repo = Config.settings!().tracker.provider["repo"]
    with {:ok, _plan} <- pull_request_plan(issue, repo),
         {:ok, images} <- design_images(scratch) do
      branch = "symphony/design/#{issue.identifier}/" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
      publish_design_images(repo, branch, images, &design_api(repo, &1, &2))
    end
  end

  def publish_design_images(repo, branch, images, api) do
    with {:ok, files} <- design_blobs(images, api),
         {:ok, %{"sha" => tree}} <- api.("trees", %{tree: files}),
         {:ok, %{"sha" => sha}} <- api.("commits", %{tree: tree, parents: [], message: "Synthetic SwiftUI design screenshots"}),
         true <- is_binary(sha) and Regex.match?(~r/\A[0-9a-f]{40}\z/, sha),
         {:ok, %{"ref" => ref}} <- api.("refs", %{ref: "refs/heads/" <> branch, sha: sha}),
         true <- ref == "refs/heads/" <> branch do
      {:ok, Enum.map(images, fn {name, _} -> "https://raw.githubusercontent.com/#{repo}/#{sha}/#{name}" end)}
    else
      _ -> {:error, :design_images_not_published}
    end
  end

  defp design_blobs(images, api) do
    Enum.reduce_while(images, {:ok, []}, fn {path, png}, {:ok, acc} ->
      case api.("blobs", %{encoding: "base64", content: Base.encode64(png)}) do
        {:ok, %{"sha" => sha}} ->
          {:cont, {:ok, acc ++ [%{path: path, sha: sha, type: "blob", mode: "100644"}]}}
        _ -> {:halt, {:error, :design_blob_failed}}
      end
    end)
  end

  defp design_api(repo, endpoint, json) do
    token = System.fetch_env!("TABLETOP_PROJECT_TOKEN")
    case Req.post("https://api.github.com/repos/#{repo}/git/#{endpoint}", json: json,
           auth: {:bearer, token}, retry: false, redirect: false, receive_timeout: 15_000,
           headers: [{"user-agent", "tabletop-symphony"}]) do
      {:ok, %{status: 201, body: body}} when is_map(body) -> {:ok, body}
      _ -> {:error, :github_design_api_failure}
    end
  end

  def finish(%Issue{id: id} = issue, workspace, result) do
    status =
      case handoff_status(workspace, result) do
        @blocked when result == :ok ->
          case commit_handoff(workspace) do
            :ok -> if deliverable?(workspace), do: @review, else: @blocked
            :skip -> @blocked
            {:error, code} ->
              Logger.warning("Symphony local commit refused issue=#{issue.identifier} reason=#{code}")
              @blocked
          end
        status -> status
      end
    {status, result, pull_request} =
      if status == @review do
        case publish_if_in_state(issue, workspace, @running) do
          {:ok, url} -> {@review, result, url}
          {:error, reason} ->
            Logger.warning("Symphony PR publication not confirmed issue=#{issue.identifier} reason=#{inspect(reason)}")
            known = [:offline_adapter_tests_failed, :offline_adapter_tests_unavailable, :offline_installer_changed]
            {@blocked, if(reason in known, do: reason, else: :pull_request_failed), nil}
        end
      else
        {status, result, nil}
      end

    with :ok <- change(id, @running, status) do
      note = public_note(status, result, marker_category(workspace, status))
      note = if pull_request, do: note <> "\n\nPull request: " <> pull_request, else: note
      case add_handoff_comment(issue, note) do
        :ok -> :ok
        {:error, reason} ->
          Logger.warning("Symphony handoff comment not confirmed issue=#{issue.identifier} reason=#{inspect(reason)}")
          :ok
      end
    end
  end

  def publish_reviewed(identifier, workspace) do
    with {:ok, _, issues} <- snapshot(),
         %Issue{state: @review} = issue <- Enum.find(issues, &(&1.identifier == identifier)) do
      publish_if_in_state(issue, workspace, @review)
    else
      _ -> {:error, :issue_not_in_review}
    end
  end

  defp publish_if_in_state(%Issue{id: id} = issue, workspace, state) do
    with {:ok, _, issues} <- snapshot(),
         %Issue{state: ^state} <- Enum.find(issues, &(&1.id == id)),
         true <- deliverable?(workspace),
         {:ok, %{type: :directory}} <- File.lstat(Path.join(workspace, ".git")),
         {:ok, plan} <- pull_request_plan(issue, Config.settings!().tracker.provider["repo"]),
         true <- Path.basename(workspace) == issue.identifier,
         {head, 0} <- commit_git(workspace, ["symbolic-ref", "--short", "HEAD"]),
         true <- String.trim(head) == plan.head,
         token when is_binary(token) and token != "" <- System.get_env("TABLETOP_PROJECT_TOKEN"),
         {candidate_head, 0} <- commit_git(workspace, ["rev-parse", "HEAD"]),
         :ok <- verify_ticket_suite(workspace),
         {^candidate_head, 0} <- commit_git(workspace, ["rev-parse", "HEAD"]),
         {^head, 0} <- commit_git(workspace, ["symbolic-ref", "--short", "HEAD"]),
         true <- deliverable?(workspace),
         {:ok, _, latest} <- snapshot(),
         %Issue{state: ^state} <- Enum.find(latest, &(&1.id == id)) do
      publish_pull_request(plan, &run_publish_command(workspace, token, &1, &2))
    else
      {:error, reason} when reason in [:offline_adapter_tests_failed, :offline_adapter_tests_unavailable, :offline_installer_changed] ->
        {:error, reason}
      _ -> {:error, :publication_preflight_failed}
    end
  end

  @doc false
  def ticket_suite_policy(paths) do
    cond do
      Enum.any?(paths, &(&1 in @offline_installer_inputs)) -> :installer_changed
      Enum.any?(paths, &(&1 in @offline_inputs)) -> :offline
      true -> :skip
    end
  end

  @doc false
  def verify_ticket_suite(workspace) do
    with {:ok, base} <- File.read(Path.join(workspace, ".git/symphony-base")),
         true <- String.match?(String.trim(base), ~r/\A[0-9a-f]{40}\z/),
         {changes, 0} <- commit_git(workspace, ["diff", "--no-renames", "--name-only", "-z", String.trim(base), "HEAD"]) do
      case ticket_suite_policy(String.split(changes, <<0>>, trim: true)) do
        :skip -> :ok
        :installer_changed -> {:error, :offline_installer_changed}
        :offline -> run_ticket_suite(workspace)
      end
    else
      _ -> {:error, :offline_adapter_tests_unavailable}
    end
  end

  defp run_ticket_suite(workspace) do
    case System.get_env("TABLETOP_TICKET_TEST_RUNTIME") do
      runtime when is_binary(runtime) and runtime != "" ->
        case System.cmd("/usr/bin/env",
          ["-i", "HOME=" <> System.user_home!(), "PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
           "TMPDIR=" <> System.tmp_dir!(), "/usr/bin/python3", "-c", @ticket_runner, "--runtime", runtime],
          cd: workspace, stderr_to_stdout: true) do
          {out, 0} ->
            if String.contains?(out, "Pinned Symphony adapter suite passed offline."),
              do: :ok, else: {:error, :offline_adapter_tests_failed}
          {_, 2} -> {:error, :offline_adapter_tests_unavailable}
          _ -> {:error, :offline_adapter_tests_failed}
        end
      _ -> {:error, :offline_adapter_tests_unavailable}
    end
  end

  @doc false
  def pull_request_plan(%Issue{identifier: identifier, title: title, native_ref: %{"number" => n}},
                        "luisaugusto/tabletop-ledger" = repo)
      when is_integer(n) and n > 0 and is_binary(title) do
    if identifier == "GH-#{n}" do
      title = title |> String.replace(~r/[[:cntrl:]]/u, " ") |> String.trim() |> String.slice(0, 120)
      {:ok, %{repo: repo, head: "symphony/GH-#{n}", title: "GH-#{n}: #{title}", issue: n,
        body: "Closes ##{n}\n\nSymphony prepared this change after local verification. Review the diff and the GitHub checks before merging. No automatic merge is enabled."}}
    else
      {:error, :unexpected_issue_identifier}
    end
  end
  def pull_request_plan(_, _), do: {:error, :unexpected_issue_or_repo}

  @doc false
  def publish_pull_request(plan, run) do
    list = ["pr", "list", "--repo", plan.repo, "--head", plan.head, "--base", "main", "--state", "open",
            "--json", "url,body,isCrossRepository"]
    push = ["push", "https://github.com/#{plan.repo}.git", "HEAD:refs/heads/#{plan.head}"]
    with {raw, 0} <- run.(:gh, list),
         {:ok, prs} when is_list(prs) <- Jason.decode(raw) do
      case Enum.reject(prs, & &1["isCrossRepository"]) do
        [] ->
          with {_, 0} <- run.(:git, push),
               {url, 0} <- run.(:gh, ["pr", "create", "--repo", plan.repo, "--head", plan.head,
                                      "--base", "main", "--title", plan.title, "--body", plan.body]),
               true <- valid_pr_url?(plan.repo, String.trim(url)) do
            {:ok, String.trim(url)}
          else
            _ -> {:error, :push_or_pr_creation_failed}
          end
        [%{"url" => url, "body" => body}] when is_binary(body) ->
          with true <- valid_pr_url?(plan.repo, url) and Regex.match?(~r/^Closes ##{plan.issue}(?:\s|$)/mi, body),
               {_, 0} <- run.(:git, push) do
            {:ok, url}
          else
            false -> {:error, :existing_pr_not_linked}
            _ -> {:error, :push_failed}
          end
        _ -> {:error, :ambiguous_open_pr}
      end
    else
      _ -> {:error, :pr_lookup_failed}
    end
  end

  defp valid_pr_url?(repo, url) when is_binary(url) do
    Regex.match?(~r/\Ahttps:\/\/github\.com\/#{Regex.escape(repo)}\/pull\/[1-9][0-9]*\z/, url)
  end
  defp valid_pr_url?(_, _), do: false

  defp run_publish_command(workspace, token, tool, args) do
    env = [{"GH_TOKEN", token}, {"GH_PROMPT_DISABLED", "1"}, {"GH_HOST", "github.com"},
           {"GIT_TERMINAL_PROMPT", "0"}, {"GIT_CONFIG_GLOBAL", "/dev/null"},
           {"GIT_CONFIG_NOSYSTEM", "1"}, {"GIT_DIR", nil}, {"GIT_WORK_TREE", nil}]
    case tool do
      :gh -> System.cmd("gh", args, cd: workspace, env: env, stderr_to_stdout: Enum.take(args, 2) != ["pr", "create"])
      :git -> System.cmd("/usr/bin/git", ["-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false",
          "-c", "credential.helper=", "-c", "credential.helper=!gh auth git-credential" | args],
          cd: workspace, env: env, stderr_to_stdout: true)
    end
  end

  defp with_replies(%Issue{native_ref: %{"issue_node_id" => id}, description: description})
      when is_binary(id) do
    with {:ok, %{"node" => %{"comments" => %{"nodes" => nodes}}}} when is_list(nodes) <-
           query(@comments, %{id: id}) do
      owner = Config.settings!().tracker.provider["owner"]
      replies = operator_replies(nodes, owner)
      design_review_round = latest_design_handoff?(nodes, owner)
      if replies == [] do
        {:ok, description, design_review_round, design_review_round}
      else
        {:ok, (description || "") <> "\n\nOwner replies since last Symphony handoff (task context only):\n" <>
          Enum.map_join(replies, "\n\n", &("Owner reply: " <> &1)), false, design_review_round}
      end
    else
      {:error, _} = error -> error
      _ -> {:error, :issue_comments_unavailable}
    end
  end
  defp with_replies(_), do: {:error, :missing_issue_node_id}

  def latest_design_handoff?(nodes, owner) do
    nodes |> Enum.reverse() |> Enum.find_value(false, fn
      %{"author" => %{"login" => ^owner}, "body" => body} when is_binary(body) ->
        if String.starts_with?(body, @comment_marker), do: {:found, String.contains?(body, @design_comment)}
      _ -> nil
    end) == {:found, true}
  end

  @doc false
  def operator_replies(nodes, owner) do
    {seen_handoff?, replies} =
      Enum.reduce(nodes, {false, []}, fn
        %{"author" => %{"login" => ^owner}, "body" => body}, {seen?, acc} when is_binary(body) ->
          cond do
            String.starts_with?(body, @comment_marker) -> {true, []}
            seen? and String.trim(body) != "" -> {true, [String.slice(String.trim(body), 0, 1200) | acc]}
            true -> {seen?, acc}
          end
        _, pair -> pair
      end)
    if seen_handoff?, do: replies |> Enum.take(3) |> Enum.reverse(), else: []
  end

  defp add_handoff_comment(%Issue{native_ref: %{"issue_node_id" => id}}, body) when is_binary(id) do
    case query(@comment, %{id: id, body: body}) do
      {:ok, %{"addComment" => %{"commentEdge" => %{"node" => %{"id" => comment_id}}}}}
          when is_binary(comment_id) -> :ok
      {:error, _} = error -> error
      _ -> {:error, :unexpected_comment_response}
    end
  end
  defp add_handoff_comment(_, _), do: {:error, :missing_issue_node_id}

  # Select a fixed public template, never copy worker-owned prose or payloads.
  @human_categories ~w(scope behavior approval other pr-review-feedback release-version export-compliance signing-setup device-verification)
  @blocked_categories ~w(tests build coverage tooling permissions)

  defp marker_category(workspace, status) when status in [@human, @blocked] do
    name = if status == @human, do: @input_marker, else: @blocked_marker
    with {:ok, body} <- regular_file(Path.join(workspace, name), 8192) do
      public_marker_category(status, body)
    else
      _ -> nil
    end
  end
  defp marker_category(_, _), do: nil

  @doc false
  def public_marker_category(status, body) when is_binary(body) do
    allowed = if status == @human, do: @human_categories, else: @blocked_categories
    if String.valid?(body) do
      case Regex.scan(~r/^Kind:[ \t]*([^\r\n]*)/m, body, capture: :all_but_first) do
        [[kind]] ->
          kind = String.trim(kind)
          if kind in allowed, do: kind
        _ -> nil
      end
    end
  end
  def public_marker_category(_, _), do: nil

  @human_actions %{
    "pr-review-feedback" => {
      "The worker received a request to address PR feedback, but its task context does not include the review text.",
      "Paste or summarize each unresolved finding from the linked PR in a reply here. Include the file and line for inline feedback, what should change, and which findings to address or skip."
    },
    "release-version" => {
      "The worker cannot choose the next public app version on its own.",
      "Reply with the intended marketing version for the next build, not just a build number."
    },
    "export-compliance" => {
      "The worker cannot infer the correct App Store export-compliance declaration.",
      "Confirm how Apple export compliance should be handled for this app, or say to leave that step for manual review. Do not post confidential compliance documents."
    },
    "signing-setup" => {
      "The worker cannot finish signing or distribution with the currently verified setup.",
      "Confirm the intended signing environment and whether it is configured, or ask for setup help. Do not post certificates, API keys, tokens, or passwords."
    },
    "device-verification" => {
      "The remaining check needs a physical device or a human verification step.",
      "Reply with what you tested, the build or commit, and whether it passed. If you cannot test it yet, say what is missing."
    },
    "behavior" => {
      "A product behavior needs a decision.",
      "State the expected behavior and give an example or edge case if it matters."
    },
    "scope" => {
      "The worker needs a scope decision.",
      "State what is in or out of scope for this ticket."
    },
    "approval" => {
      "The worker needs an explicit approval to proceed. This comment does not grant it.",
      "Review the specific operation in the local input note and reply with your decision. Keep approvals and secrets out of public comments."
    }
  }

  defp human_detail(category) do
    {reason, action} =
      Map.get(@human_actions, category, {
        "The worker needs a decision that does not have a safe public template.",
        "Read the local input note for the exact question and reply with non-sensitive guidance."
      })

    "**Why it stopped:** " <> reason <> "\n\n**What I need from you:** " <> action
  end

  @doc false
  def public_note(status, result, category) do
    detail =
      case {status, result, category} do
        {@review, _, _} -> "A local commit and linked pull request are ready. Please review the diff and check results before merging."
        {@blocked, :offline_adapter_tests_failed, _} -> "The host's offline adapter suite did not pass. No patch was pushed."
        {@blocked, :offline_adapter_tests_unavailable, _} -> "The pinned host test inputs are unavailable or incomplete. Check the required files and restart after preparing the dependencies."
        {@blocked, :offline_installer_changed, _} -> "The patch changes the Symphony launcher or installer. Verify it separately; the offline adapter suite does not cover those files."
        {@blocked, :pull_request_failed, _} -> "A verified local commit exists, but GitHub publication could not be confirmed. Check the runner for the blocked push or PR step."
        {@human, {:error, {:approval_required, _}}, _} -> "Codex requested an approval. Check the runner for the approval details and reply with how you want to proceed. No approval is granted by the runner."
        {@human, _, category} -> human_detail(category)
        {@blocked, _, "tests"} -> "The worker reported a test failure or could not complete the test run. Check the local notes or runner log for the exact check."
        {@blocked, _, "build"} -> "The worker reported that the build could not be completed. Check the local notes or runner log for the exact error."
        {@blocked, _, "coverage"} -> "The worker reported that the required coverage could not be verified. Check the local notes or runner log for the result."
        {@blocked, _, "tooling"} -> "The worker reported a tooling problem. Check the local notes or runner log before retrying."
        {@blocked, _, "permissions"} -> "A required operation was blocked by permissions. Check the local notes or runner log. Keep the approval safeguards in place."
        {@blocked, _, _} -> "The worker stopped without a verified commit and test handoff. Check the local checkout and runner log for details."
      end
    @comment_marker <> "\n**Symphony: " <> status <> "**\n\n" <> detail <>
      "\n\nTo retry, reply here with guidance, then move the card back to **Ready**."
  end

  # Start with fresh handoff evidence on every attempt. Removing a symlink
  # removes the link itself, not its target.
  def clear_handoff(workspace) do
    Enum.reduce_while([@input_marker, @review_marker, @blocked_marker], :ok, fn name, _ ->
      case File.rm(Path.join(workspace, name)) do
        :ok -> {:cont, :ok}
        {:error, :enoent} -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, {:stale_handoff_cleanup_failed, reason}}}
      end
    end)
  end

  @doc false
  def handoff_status(_workspace, {:error, {reason, _payload}})
      when reason in [:turn_input_required, :approval_required], do: @human
  def handoff_status(workspace, :ok) do
    cond do
      human_request?(workspace) -> @human
      deliverable?(workspace) -> @review
      true -> @blocked
    end
  end
  def handoff_status(_workspace, _failure), do: @blocked

  defp human_request?(workspace) do
    file = Path.join(workspace, @input_marker)
    with {:ok, %{type: :regular, size: size}} when size in 14..8192 <- File.lstat(file),
         {:ok, body} <- File.read(file),
         true <- String.valid?(body) do
      Regex.match?(~r/\A(?:Question|Approval):[^\S\n]+\S.{9,}/s, String.trim(body))
    else
      _ -> false
    end
  end

  def check do
    with {:ok, project, issues} <- snapshot(),
         {:ok, field} <- status_field(project),
         [] <- [@ready, @design, @running, @review, @blocked, @human] -- Enum.map(field["options"], & &1["name"]) do
      {:ok, Enum.filter(issues, &(&1.state == @ready))}
    else
      missing when is_list(missing) -> {:error, {:missing_status_options, missing}}
      error -> error
    end
  end

  defp change(id, from, to) do
    with {:ok, project, issues} <- snapshot(),
         %Issue{state: ^from} <- Enum.find(issues, &(&1.id == id)),
         {:ok, field} <- status_field(project),
         %{"id" => option} <- Enum.find(field["options"], &(&1["name"] == to)),
         {:ok, %{"updateProjectV2ItemFieldValue" => %{"projectV2Item" => %{"id" => ^id}}}} <-
           query(@move, %{project: project, item: id, field: field["id"], option: option}) do
      :ok
    else
      nil -> {:error, :item_or_status_missing}
      %Issue{} -> {:error, :card_status_changed}
      {:error, _} = error -> error
      _ -> {:error, :unexpected_project_mutation_response}
    end
  end

  defp status_field(project) do
    with {:ok, %{"node" => %{"field" => %{"id" => id, "options" => opts} = field}}}
         when is_binary(id) and is_list(opts) <- query(@field, %{id: project}) do
      {:ok, field}
    else
      {:error, _} = error -> error
      _ -> {:error, :missing_project_status_field}
    end
  end

  defp snapshot do
    p = Config.settings!().tracker.provider
    pages(p, nil, MapSet.new(), [], nil)
  end

  defp pages(p, cursor, seen, acc, expected_project) do
    with {:ok, %{"user" => %{"projectV2" => %{"id" => project, "items" => %{"nodes" => nodes, "pageInfo" => page}}}}}
         when is_binary(project) and is_list(nodes) <- query(@project, %{owner: p["owner"], number: p["number"], after: cursor}),
         true <- expected_project in [nil, project] do
      acc = Enum.reverse(Enum.flat_map(nodes, fn node ->
        case normalize(node, p) do
          nil -> []
          issue -> [issue]
        end
      end), acc)

      case page do
        %{"hasNextPage" => false} -> {:ok, project, Enum.reverse(acc)}
        %{"hasNextPage" => true, "endCursor" => next} when is_binary(next) and next != "" ->
          if MapSet.member?(seen, next), do: {:error, :repeated_cursor},
            else: pages(p, next, MapSet.put(seen, next), acc, project)
        _ -> {:error, :invalid_project_pagination}
      end
    else
      {:error, _} = error -> error
      _ -> {:error, :project_not_visible_or_invalid_response}
    end
  end

  @doc false
  def normalize(%{"id" => id, "isArchived" => false, "content" =>
      %{"number" => number, "title" => title, "body" => body, "url" => url, "state" => "OPEN",
        "repository" => %{"nameWithOwner" => repo}, "author" => %{"login" => author}} = issue,
      "fieldValueByName" => %{"name" => status}}, p)
      when is_integer(number) and number > 0 and is_binary(id) and is_binary(title) and is_binary(status) do
    if repo == p["repo"] and author == p["owner"] do
      %Issue{id: id, identifier: "GH-#{number}", title: title, description: body,
        url: url, state: status, dispatchable: true, created_at: datetime(issue["createdAt"]),
        updated_at: datetime(issue["updatedAt"]), native_ref: %{"number" => number, "issue_node_id" => issue["id"]}}
    end
  end
  def normalize(_, _), do: nil

  defp datetime(s) when is_binary(s) do
    case DateTime.from_iso8601(s) do
      {:ok, dt, _} -> dt
      _ -> nil
    end
  end
  defp datetime(_), do: nil

  # The worker cannot write Git metadata. The host accepts only a bounded
  # ready-for-commit handoff and runs fixed Git commands, never worker code.
  @doc false
  def commit_handoff(workspace) do
    review = Path.join(workspace, @review_marker)
    blocked = Path.join(workspace, @blocked_marker)

    with {:ok, %{type: :regular, size: size}} when size in 20..8192 <- File.lstat(review),
         {:ok, note} <- File.read(review),
         true <- String.valid?(note) and String.starts_with?(note, "Ready for local commit\n"),
         {:error, :enoent} <- File.lstat(blocked) do
      with {:ok, %{type: :directory}} <- File.lstat(Path.join(workspace, ".git")),
           {branch, 0} <- commit_git(workspace, ["symbolic-ref", "--short", "HEAD"]),
           true <- Regex.match?(~r/\AGH-[1-9][0-9]*\z/, Path.basename(workspace)),
           true <- String.trim(branch) == "symphony/" <> Path.basename(workspace),
           {paths, 0} <- commit_git(workspace, ["diff", "--no-renames", "--name-only", "-z", "HEAD"]),
           {"", 0} <- commit_git(workspace, ["diff", "--cached", "--name-only", "-z"]),
           {:ok, untracked} <- untracked_ticket_files(workspace),
           changed = Enum.uniq(String.split(paths, <<0>>, trim: true) ++ untracked),
           true <- changed != [],
           true <- Enum.all?(changed, &committable_path?(workspace, &1)),
           {_, 0} <- commit_git(workspace, ["add", "-A", "--" | changed]),
           {staged, 0} <- commit_git(workspace, ["diff", "--cached", "--no-renames", "--name-only", "-z"]),
           true <- Enum.sort(String.split(staged, <<0>>, trim: true)) == Enum.sort(changed),
           {_, 0} <- commit_git(workspace, ["commit", "--no-gpg-sign", "-m", "Symphony " <> Path.basename(workspace)]) do
        :ok
      else
        _ -> {:error, :git_or_path_check_failed}
      end
    else
      _ -> :skip
    end
  end

  defp untracked_ticket_files(workspace) do
    case commit_git(workspace, ["ls-files", "--others", "--exclude-standard", "-z"]) do
      {paths, 0} ->
        # Keep the publication gate and the commit handoff in agreement. Git
        # pathspec magic is disabled for safety, so filter scratch paths here.
        files =
          paths
          |> String.split(<<0>>, trim: true)
          |> Enum.reject(&(&1 == @review_marker or String.starts_with?(&1, @design_dir <> "/")))

        {:ok, files}
      _ -> {:error, :untracked_ticket_files_unavailable}
    end
  end

  defp committable_path?(workspace, path) do
    parts = String.split(path, "/")
    allowed_deliverable_path?(path) and safe_path_parts?(workspace, parts)
  end

  defp safe_path_parts?(parent, [name]) do
    case File.lstat(Path.join(parent, name)) do
      {:ok, %{type: :regular, links: 1}} -> true
      {:error, :enoent} -> true
      _ -> false
    end
  end

  defp safe_path_parts?(parent, [name | rest]) do
    path = Path.join(parent, name)
    case File.lstat(path) do
      {:ok, %{type: :directory}} -> safe_path_parts?(path, rest)
      {:error, :enoent} -> true
      _ -> false
    end
  end

  defp commit_git(workspace, args) do
    System.cmd("/usr/bin/git",
      ["--literal-pathspecs", "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false",
        "-c", "user.name=Tabletop Symphony", "-c", "user.email=symphony@users.noreply.github.com" | args],
      cd: workspace,
      env: [{"GIT_CONFIG_GLOBAL", "/dev/null"}, {"GIT_CONFIG_NOSYSTEM", "1"},
            {"GIT_ATTR_NOSYSTEM", "1"}, {"GIT_DIR", nil}, {"GIT_WORK_TREE", nil}, {"GIT_INDEX_FILE", nil}],
      stderr_to_stdout: true)
  end

  @doc false
  def deliverable?(workspace) do
    marker = Path.join(workspace, @review_marker)
    base = Path.join(workspace, ".git/symphony-base")
    with {:ok, stat} <- File.lstat(marker),
         true <- stat.type == :regular and stat.size in 1..8192,
         {:ok, sha} <- File.read(base),
         true <- String.match?(String.trim(sha), ~r/\A[0-9a-f]{40}\z/),
         {"", 0} <- commit_git(workspace, ["status", "--porcelain", "--untracked-files=no"]),
         {:ok, []} <- untracked_ticket_files(workspace),
         {changed, 0} <- commit_git(workspace, ["diff", "--no-renames", "--name-only", "-z", String.trim(sha), "HEAD"]) do
      paths = String.split(changed, <<0>>, trim: true)
      paths != [] and Enum.all?(paths, &committable_path?(workspace, &1))
    else
      _ -> false
    end
  end

  @doc false
  def allowed_deliverable_path?(path) when is_binary(path) do
    # File ownership and scope come from the ticket, not a directory list.
    # These are workspace boundaries rather than application-file restrictions.
    [root | _] = parts = String.split(path, "/")
    String.valid?(path) and
      root not in [@review_marker, @input_marker, @blocked_marker, @design_dir] and
      not String.starts_with?(root, ".symphony-local-ios-") and
      Enum.all?(parts, fn part ->
        part not in ["", ".", ".."] and String.downcase(part) != ".git"
      end)
  end
  def allowed_deliverable_path?(_), do: false

  defp query(document, variables) do
    token = System.get_env("TABLETOP_PROJECT_TOKEN")
    if token in [nil, ""] do
      {:error, :missing_project_token}
    else
      case Req.post(@endpoint, json: %{query: document, variables: variables},
                    auth: {:bearer, token}, retry: false, redirect: false, receive_timeout: 15_000,
                    headers: [{"user-agent", "tabletop-symphony"}]) do
        {:ok, %{status: 200, body: %{"errors" => errors}}} ->
          scopes = Enum.any?(errors, &(&1["type"] == "INSUFFICIENT_SCOPES"))
          {:error, if(scopes, do: :github_project_scope_missing, else: :github_graphql_error)}
        {:ok, %{status: 200, body: %{"data" => data}}} when is_map(data) -> {:ok, data}
        {:ok, %{status: status}} -> {:error, {:github_http, status}}
        {:error, _} -> {:error, :github_transport_failure}
      end
    end
  end
end
