defmodule SymphonyElixir.GitHubProjects.Adapter do
  @moduledoc "Read GitHub Project v2 statuses and advance only the worker's own approved item."
  @behaviour SymphonyElixir.Tracker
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
            number title body url state createdAt updatedAt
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

  def claim(%Issue{id: id}), do: change(id, @ready, @running)

  def finish(%Issue{id: id}, workspace, result) do
    status = handoff_status(workspace, result)
    change(id, @running, status)
  end

  # Start with fresh handoff evidence on every attempt. Removing a symlink
  # removes the link itself, not its target.
  def clear_handoff(workspace) do
    Enum.reduce_while([@input_marker, @review_marker], :ok, fn name, _ ->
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
        updated_at: datetime(issue["updatedAt"]), native_ref: %{"number" => number}}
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

  @doc false
  def deliverable?(workspace) do
    marker = Path.join(workspace, @review_marker)
    base = Path.join(workspace, ".git/symphony-base")
    with {:ok, stat} <- File.lstat(marker),
         true <- stat.type == :regular and stat.size in 1..8192,
         {:ok, sha} <- File.read(base),
         true <- String.match?(String.trim(sha), ~r/\A[0-9a-f]{40}\z/),
         {"", 0} <- System.cmd("git", ["status", "--porcelain", "--untracked-files=no"], cd: workspace),
         {changed, 0} <- System.cmd("git", ["diff", "--name-only", String.trim(sha), "HEAD", "--",
                                            "GameJournal", "GameJournal.xcodeproj", "Tests"], cd: workspace) do
      String.trim(changed) != ""
    else
      _ -> false
    end
  end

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
