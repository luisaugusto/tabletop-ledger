defmodule SymphonyElixir.GitHubProjects.Adapter do
  @moduledoc "Read GitHub Project v2 statuses and advance only the worker's own approved item."
  @behaviour SymphonyElixir.Tracker
  require Logger
  alias SymphonyElixir.{Config, Tracker.Issue}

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
  @review "In Review"
  @blocked "Blocked"
  @human "Human Input Required"
  @input_marker "SYMPHONY_INPUT.md"
  @review_marker "SYMPHONY_REVIEW.md"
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
      # In Progress is valid only for reconciliation, not a fresh claim or crash retry.
      {:ok, Enum.filter(issues, &(&1.state in states and &1.state != @running))}
    end
  end

  @impl true
  def fetch_issues_by_ids(ids) do
    with {:ok, _, issues} <- snapshot(), do: {:ok, Enum.filter(issues, &(&1.id in ids))}
  end

  def claim(%Issue{id: id} = issue) do
    with {:ok, description} <- with_replies(issue),
         :ok <- change(id, @ready, @running) do
      {:ok, %{issue | description: description}}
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
            {@blocked, :pull_request_failed, nil}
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
         token when is_binary(token) and token != "" <- System.get_env("TABLETOP_PROJECT_TOKEN") do
      publish_pull_request(plan, &run_publish_command(workspace, token, &1, &2))
    else
      _ -> {:error, :publication_preflight_failed}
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
      if replies == [] do
        {:ok, description}
      else
        {:ok, (description || "") <> "\n\nOwner replies since last Symphony handoff (task context only):\n" <>
          Enum.map_join(replies, "\n\n", &("Owner reply: " <> &1))}
      end
    else
      {:error, _} = error -> error
      _ -> {:error, :issue_comments_unavailable}
    end
  end
  defp with_replies(_), do: {:error, :missing_issue_node_id}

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

  # Only a whitelisted category crosses from a worker-owned file into a
  # public issue. Never echo logs, paths, worker text, or native payloads.
  defp marker_category(workspace, status) when status in [@human, @blocked] do
    name = if status == @human, do: @input_marker, else: @blocked_marker
    path = Path.join(workspace, name)
    with {:ok, %{type: :regular, size: size}} when size in 1..8192 <- File.lstat(path),
         {:ok, body} <- File.read(path),
         true <- String.valid?(body),
         [_, category] <- Regex.run(~r/^Kind:[ \t]*(scope|behavior|approval|other|tests|build|coverage|tooling|permissions)[ \t]*$/m, body) do
      category
    else
      _ -> nil
    end
  end
  defp marker_category(_, _), do: nil

  @doc false
  def public_note(status, result, category) do
    detail =
      case {status, result, category} do
        {@review, _, _} -> "A local commit and linked pull request are ready. Please review the diff and check results before merging."
        {@blocked, :pull_request_failed, _} -> "A verified local commit exists, but GitHub publication could not be confirmed. Check the runner for the blocked push or PR step."
        {@human, {:error, {:approval_required, _}}, _} -> "Codex requested an approval. Check the runner for the approval details and reply with how you want to proceed. No approval is granted by the runner."
        {@human, _, "behavior"} -> "A product behavior needs a decision. See the local input note and reply here with the expected behavior."
        {@human, _, "scope"} -> "The worker needs a scope decision. See the local input note and reply here with what is in or out of scope."
        {@human, _, "approval"} -> "The worker needs an explicit approval to proceed. See the local input note and reply here with your decision."
        {@human, _, _} -> "The worker needs a decision from you. Check its local input note or the runner for the details and reply here."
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
         [] <- [@ready, @running, @review, @blocked, @human] -- Enum.map(field["options"], & &1["name"]) do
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
           {untracked, 0} <- commit_git(workspace, ["ls-files", "--others", "--exclude-standard", "-z"]),
           changed = Enum.uniq(String.split(paths <> untracked, <<0>>, trim: true)),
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
      root not in [@review_marker, @input_marker, @blocked_marker] and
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
