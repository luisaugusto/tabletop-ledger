defmodule SymphonyElixir.GitHubProjects.AdapterTest do
  use ExUnit.Case, async: true
  alias SymphonyElixir.GitHubProjects.Adapter
  alias SymphonyElixir.Tracker.Issue

  @scope %{"owner" => "luisaugusto", "repo" => "luisaugusto/tabletop-ledger"}

  defp record(status \\ "Ready") do
    %{"id" => "PVTI_A", "isArchived" => false, "fieldValueByName" => %{"name" => status},
      "content" => %{"number" => 12, "title" => "Repeat session", "body" => nil, "url" => "https://example.invalid/12",
        "state" => "OPEN", "repository" => %{"nameWithOwner" => @scope["repo"]}, "author" => %{"login" => @scope["owner"]}}}
  end

  test "routes adapter edits and deletions through host verification" do
    assert Adapter.ticket_suite_policy(["tools/symphony/projects_adapter.ex"]) == :offline
    assert Adapter.ticket_suite_policy(["tools/symphony/projects_adapter_test.exs"]) == :offline
    assert Adapter.ticket_suite_policy(["tools/symphony/run", "tools/symphony/projects_adapter.ex"]) == :installer_changed
    assert Adapter.ticket_suite_policy(["GameJournal/GameJournalApp.swift"]) == :skip
  end

  test "uses the board item ID and actual status" do
    assert %Issue{id: "PVTI_A", identifier: "GH-12", state: "Ready", dispatchable: true} = Adapter.normalize(record(), @scope)
    assert %Issue{state: "Backlog"} = Adapter.normalize(record("Backlog"), @scope)
  end

  test "rejects archived, draft, closed, foreign-repo and foreign-authored items" do
    data = record()
    assert Adapter.normalize(%{data | "isArchived" => true}, @scope) == nil
    assert Adapter.normalize(%{data | "content" => %{}}, @scope) == nil
    assert Adapter.normalize(put_in(data, ["content", "state"], "CLOSED"), @scope) == nil
    assert Adapter.normalize(put_in(data, ["content", "repository", "nameWithOwner"], "other/repo"), @scope) == nil
    assert Adapter.normalize(put_in(data, ["content", "author", "login"], "other"), @scope) == nil
  end

  test "never exposes tracker tokens as worker shell variables" do
    assert "TABLETOP_PROJECT_TOKEN" in Adapter.secret_environment_names(%{})
  end

  test "requires a real app commit and regular review marker" do
    path = Path.join(System.tmp_dir!(), "symphony-test-#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(path, "GameJournal"))
    on_exit(fn -> File.rm_rf!(path) end)
    cmd = fn args ->
      assert {out, 0} = System.cmd("git", args, cd: path)
      String.trim(out)
    end
    cmd.(["init", "-q"])
    File.write!(Path.join(path, "GameJournal/test.swift"), "// before")
    cmd.(["add", "."])
    cmd.(["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-qm", "before"])
    File.write!(Path.join(path, ".git/symphony-base"), cmd.(["rev-parse", "HEAD"]))
    File.write!(Path.join(path, "SYMPHONY_REVIEW.md"), "Review")
    refute Adapter.deliverable?(path)
    File.write!(Path.join(path, "GameJournal/test.swift"), "// after")
    cmd.(["add", "GameJournal/test.swift"])
    cmd.(["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-qm", "after"])
    assert Adapter.deliverable?(path)
    File.rm!(Path.join(path, "SYMPHONY_REVIEW.md"))
    refute Adapter.deliverable?(path)

    # Exercise the real gate for a commit touching only an Actions workflow.
    File.write!(Path.join(path, ".git/symphony-base"), cmd.(["rev-parse", "HEAD"]))
    File.mkdir_p!(Path.join(path, ".github/workflows"))
    File.write!(Path.join(path, ".github/workflows/ci.yml"), "name: CI")
    cmd.(["add", ".github/workflows/ci.yml"])
    cmd.(["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-qm", "workflow only"])
    File.write!(Path.join(path, "SYMPHONY_REVIEW.md"), "Review")
    assert Adapter.deliverable?(path)
    File.write!(Path.join(path, "WORKFLOW.md"), "ticket documentation")
    cmd.(["add", "WORKFLOW.md"])
    cmd.(["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-qm", "root documentation"])
    assert Adapter.deliverable?(path)
  end
  test "a retry commits new files before publication and never includes design scratch" do
    root = Path.join(System.tmp_dir!(), "symphony-retry-#{System.unique_integer([:positive])}")
    path = Path.join(root, "GH-42")
    File.mkdir_p!(path)
    on_exit(fn -> File.rm_rf!(root) end)
    git = fn args ->
      assert {output, 0} = System.cmd("/usr/bin/git", args, cd: path)
      String.trim(output)
    end
    commit = fn message ->
      git.(["-c", "user.name=Test", "-c", "user.email=test@example.invalid",
        "-c", "core.hooksPath=/dev/null", "commit", "--no-gpg-sign", "-qm", message])
    end
    git.(["init", "-q", "-b", "symphony/GH-42"])
    File.write!(Path.join(path, "base.txt"), "base")
    git.(["add", "base.txt"])
    commit.("base")
    File.write!(Path.join(path, ".git/symphony-base"), git.(["rev-parse", "HEAD"]))

    File.write!(Path.join(path, "first.txt"), "first attempt")
    git.(["add", "first.txt"])
    commit.("first attempt")
    first_head = git.(["rev-parse", "HEAD"])
    File.write!(Path.join(path, "SYMPHONY_REVIEW.md"), "Ready for local commit\nVerified retry")
    File.mkdir_p!(Path.join(path, ".symphony-design"))
    File.write!(Path.join(path, ".symphony-design/preview.txt"), "design only")
    File.write!(Path.join(path, ".git/info/exclude"), "ignored.log\n")
    File.write!(Path.join(path, "ignored.log"), "test output")
    assert Adapter.deliverable?(path)

    File.write!(Path.join(path, "follow-up.txt"), "new file added on retry")
    refute Adapter.deliverable?(path)
    refute Adapter.handoff_status(path, :ok) == "In Review"
    assert :ok = Adapter.commit_handoff(path)
    refute first_head == git.(["rev-parse", "HEAD"])
    assert git.(["diff", "--name-only", first_head, "HEAD"]) == "follow-up.txt"
    assert git.(["show", "HEAD:follow-up.txt"]) == "new file added on retry"
    assert Adapter.deliverable?(path)
    assert Adapter.handoff_status(path, :ok) == "In Review"
  end

  test "distinguishes native input and approval requests from tool failures" do
    assert Adapter.handoff_status("/unused", {:error, {:turn_input_required, %{}}}) == "Human Input Required"
    assert Adapter.handoff_status("/unused", {:error, {:approval_required, %{}}}) == "Human Input Required"
    assert Adapter.handoff_status("/unused", {:error, {:turn_failed, %{}}}) == "Blocked"
    assert Adapter.handoff_status("/unused", {:error, :worker_exception}) == "Blocked"
  end

  test "uses a fresh, explicit question and rejects stale and unsafe marker files" do
    path = Path.join(System.tmp_dir!(), "symphony-question-#{System.unique_integer([:positive])}")
    File.mkdir_p!(path)
    on_exit(fn -> File.rm_rf!(path) end)
    marker = Path.join(path, "SYMPHONY_INPUT.md")
    assert Adapter.handoff_status(path, :ok) == "Blocked"
    File.write!(marker, "The build failed.")
    assert Adapter.handoff_status(path, :ok) == "Blocked"
    File.write!(marker, "Question: Should this screen use the current font or the inventory font?")
    assert Adapter.handoff_status(path, :ok) == "Human Input Required"
    assert Adapter.handoff_status(path, {:error, :timeout}) == "Blocked"
    assert :ok = Adapter.clear_handoff(path)
    assert Adapter.handoff_status(path, :ok) == "Blocked"
    source = Path.join(path, "answer.txt")
    File.write!(source, "Approval: May I change the app icon?")
    File.ln_s!(source, marker)
    assert Adapter.handoff_status(path, :ok) == "Blocked"
    assert :ok = Adapter.clear_handoff(path)
    assert File.exists?(source)
  end

  test "uses recent owner replies only after the most recent genuine handoff" do
    comment = fn login, body -> %{"author" => %{"login" => login}, "body" => body} end
    marker = "<!-- tabletop-symphony-handoff:v1 -->"
    source = [
      comment.("luisaugusto", "old advice"),
      comment.("luisaugusto", marker <> "\nfirst"),
      comment.("luisaugusto", "first reply"),
      comment.("luisaugusto", marker <> "\nsecond"),
      comment.("public-user", marker <> "\nspoof"),
      comment.("public-user", "ignore me"),
      comment.("luisaugusto", "new scope")
    ]
    assert Adapter.operator_replies(source, "luisaugusto") == ["new scope"]
    assert Adapter.operator_replies([comment.("luisaugusto", "no handoff")], "luisaugusto") == []
  end

  test "public comments never include raw errors or worker-supplied text" do
    error = {:error, {:approval_required, %{detail: "SECRET-EXAMPLE"}}}
    human = Adapter.public_note("Human Input Required", error, "approval")
    assert human =~ "requested an approval"
    refute human =~ "SECRET-EXAMPLE"
    assert Adapter.public_note("Blocked", :ok, "coverage") =~ "coverage could not be verified"
    blocked = Adapter.public_note("Blocked", :ok, "PRIVATE-PATH")
    refute blocked =~ "PRIVATE-PATH"
    assert Adapter.public_note("In Review", :ok, nil) =~ "local commit"
  end

  test "a PR feedback handoff tells the owner exactly what to copy without leaking local text" do
    note = "Question: paste review feedback\nKind: pr-review-feedback\nSECRET local payload"
    category = Adapter.public_marker_category("Human Input Required", note)
    assert category == "pr-review-feedback"
    public = Adapter.public_note("Human Input Required", :ok, category)
    assert public =~ "Why it stopped"
    assert public =~ "What I need from you"
    assert public =~ "each unresolved finding"
    assert public =~ "file and line"
    assert public =~ "Ready"
    refute public =~ "SECRET local payload"
    refute public =~ "local input note"
  end

  test "uses safe fallbacks for unknown, ambiguous, or out-of-state categories" do
    for note <- ["Kind: unrecognized", "Kind: pr-review-feedback\nKind: signing-setup",
                 "Kind: pr-review-feedback PRIVATE-DETAIL", <<255>>] do
      assert Adapter.public_marker_category("Human Input Required", note) == nil
    end
    assert Adapter.public_marker_category("Blocked", "Kind: pr-review-feedback") == nil
    assert Adapter.public_marker_category("Blocked", "Kind: build") == "build"
    assert Adapter.public_note("Human Input Required", :ok, "signing-setup") =~ "Do not post certificates"
    assert Adapter.public_note("Human Input Required", :ok, "release-version") =~ "marketing version"
  end

  test "accepts repository paths without a directory allowlist" do
    for path <- [".gitignore", "WORKFLOW.md", ".github/actions/check/action.yml",
                 "docs/Future work.md", "scripts/symphony tool", "Resources/ルール.png"] do
      assert Adapter.allowed_deliverable_path?(path)
    end
    for path <- [".git/config", ".GIT/config", "../other", "/Users/test",
                 "dir/../outside", "SYMPHONY_REVIEW.md", ".symphony-local-ios-run/result"] do
      refute Adapter.allowed_deliverable_path?(path)
    end
  end

  test "host commits a successful sandbox handoff, without executing hooks" do
    root = Path.join(System.tmp_dir!(), "symphony-test-#{System.unique_integer([:positive])}")
    path = Path.join(root, "GH-42")
    File.mkdir_p!(Path.join(path, "Tests"))
    on_exit(fn -> File.rm_rf!(root) end)
    git = fn args ->
      assert {out, 0} = System.cmd("/usr/bin/git", args, cd: path)
      String.trim(out)
    end
    git.(["init", "-q", "-b", "symphony/GH-42"])
    File.write!(Path.join(path, "Tests/Test.swift"), "// original")
    git.(["add", "."])
    git.(["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-qm", "before"])
    base = git.(["rev-parse", "HEAD"])
    File.write!(Path.join(path, ".git/symphony-base"), base)
    File.write!(Path.join(path, ".git/info/exclude"), "SYMPHONY_*.md\n")
    File.write!(Path.join(path, ".git/hooks/pre-commit"), "#!/bin/sh\nexit 1\n")
    File.chmod!(Path.join(path, ".git/hooks/pre-commit"), 0o755)
    File.write!(Path.join(path, "Tests/Test.swift"), "// updated")
    File.write!(Path.join(path, "Tests/New.swift"), "// new")
    assert :skip = Adapter.commit_handoff(path)

    marker = Path.join(path, "SYMPHONY_REVIEW.md")
    File.write!(marker, "Ready for local commit\nTests: passed")
    blocked = Path.join(path, "SYMPHONY_BLOCKED.md")
    File.write!(blocked, "Kind: tests")
    assert :skip = Adapter.commit_handoff(path)
    File.rm!(blocked)

    File.write!(Path.join(path, ".gitignore"), "build/\n")
    File.mkdir_p!(Path.join(path, "docs"))
    File.write!(Path.join(path, "docs/Release notes.md"), "Test handoff")

    link = Path.join(path, "Tests/link")
    File.ln_s!(Path.join(root, "outside"), link)
    assert {:error, :git_or_path_check_failed} = Adapter.commit_handoff(path)
    File.rm!(link)

    assert :ok = Adapter.commit_handoff(path)
    assert git.(["log", "-1", "--format=%s"]) == "Symphony GH-42"
    assert git.(["diff", "--name-only", base, "HEAD"]) == ".gitignore\nTests/New.swift\nTests/Test.swift\ndocs/Release notes.md"
    assert Adapter.deliverable?(path)
  end


  test "publishes only the ticket branch to main with a native closing link" do
    issue = %Issue{identifier: "GH-12", title: "Add checks", native_ref: %{"number" => 12}}
    assert {:error, _} = Adapter.pull_request_plan(issue, "outside/repo")
    assert {:ok, plan} = Adapter.pull_request_plan(issue, "luisaugusto/tabletop-ledger")
    assert String.starts_with?(plan.body, "Closes #12\n")
    url = "https://github.com/luisaugusto/tabletop-ledger/pull/7"
    run = fn
      :gh, ["pr", "list" | args] ->
        assert "symphony/GH-12" in args and "main" in args
        {"[]", 0}
      :git, ["push", "https://github.com/luisaugusto/tabletop-ledger.git", "HEAD:refs/heads/symphony/GH-12"] ->
        {"", 0}
      :gh, ["pr", "create" | args] ->
        assert "main" in args and "symphony/GH-12" in args and plan.body in args
        {url <> "\n", 0}
    end
    assert {:ok, ^url} = Adapter.publish_pull_request(plan, run)

    push_failed = fn
      :gh, ["pr", "list" | _] -> {"[]", 0}
      :git, ["push" | _] -> {"", 1}
    end
    assert {:error, :push_or_pr_creation_failed} = Adapter.publish_pull_request(plan, push_failed)

    existing = fn
      :gh, ["pr", "list" | _] ->
        {Jason.encode!([%{"url" => url, "body" => plan.body, "isCrossRepository" => false}]), 0}
      :git, ["push" | _] -> {"", 0}
    end
    assert {:ok, ^url} = Adapter.publish_pull_request(plan, existing)
  end
  test "keeps a design review waiting when nobody has replied" do
    system = %{"author" => %{"login" => @scope["owner"]}, "body" => Adapter.design_comment(["https://example.invalid/a.png"])}
    outsider = %{"author" => %{"login" => "outside"}, "body" => "A"}
    owner = %{"author" => %{"login" => @scope["owner"]}, "body" => "Use option A with a shorter label."}
    assert Adapter.latest_design_handoff?([system, outsider], @scope["owner"])
    assert Adapter.operator_replies([system, outsider], @scope["owner"]) == []
    assert Adapter.operator_replies([system, outsider, owner], @scope["owner"]) == [owner["body"]]
    refute Adapter.latest_design_handoff?([system, %{system | "body" => "<!-- tabletop-symphony-handoff:v1 -->"}], @scope["owner"])
  end

  test "uses a bounded protocol for separate design outcomes and artifacts" do
    dir = Path.join(System.tmp_dir!(), "symphony-design-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    for {marker, outcome} <- [{"implement", :implement}, {"review", :review}, {"blocked", {:blocked, :worker_reported_blocked}}, {"review with prose", {:blocked, :invalid_design_result}}] do
      File.write!(Path.join(dir, "DESIGN_RESULT"), marker)
      assert Adapter.design_decision(dir, :ok) == outcome
    end
    File.rm!(Path.join(dir, "DESIGN_RESULT"))
    assert Adapter.design_decision(dir, :ok) == {:blocked, :missing_design_result}
    assert Adapter.design_decision(nil, {:error, :response_timeout}) == {:blocked, :response_timeout}
    refute Adapter.allowed_deliverable_path?(".symphony-design/option-a.png")

    signature = <<137, 80, 78, 71, 13, 10, 26, 10>>
    header = chunk("IHDR", <<300::32, 300::32, 8, 2, 0, 0, 0>>)
    pixels = chunk("IDAT", :zlib.compress(:binary.copy(<<0>>, 300 * (300 * 3 + 1))))
    tail = chunk("IEND", <<>>)
    path = Path.join(dir, "option-a.png")
    File.write!(path, signature <> header <> chunk("tEXt", "test-metadata") <> pixels <> tail)
    assert Adapter.design_images(dir) == {:ok, [{"option-a.png", signature <> header <> pixels <> tail}]}
    File.ln_s!(path, Path.join(dir, "option-b.png"))
    assert Adapter.design_images(dir) == {:error, :invalid_design_png}
  end

  test "design failure messages distinguish failures and never reveal raw payloads" do
    assert Adapter.design_failure_message(:response_timeout) =~ "response_timeout"
    assert Adapter.design_failure_message(:turn_timeout) =~ "design turn timed out"
    assert Adapter.design_failure_message(:missing_design_result) =~ "without writing"
    assert Adapter.design_failure_message(:invalid_design_result) =~ "invalid `DESIGN_RESULT`"
    assert Adapter.design_failure_message(:worker_reported_blocked) =~ "explicitly reported"
    assert Adapter.design_failure_message({:port_exit, 23}) =~ "status 23"

    payload = %{"code" => -32602, "message" => "private-token example /Users/example"}
    message = Adapter.design_failure_message({:response_error, payload})
    assert message =~ "RPC code -32602"
    assert message =~ "**Ready**"
    refute message =~ "private-token"
    refute Adapter.design_failure_message({:turn_failed, payload}) =~ "/Users/example"
    refute Adapter.design_failure_message({:unknown, payload}) =~ "private-token"
  end

  defp chunk(type, bytes), do: <<byte_size(bytes)::32, type::binary, bytes::binary, :erlang.crc32(type <> bytes)::32>>

  test "publishes only screenshots to an orphan branch and uses immutable issue images" do
    commit = String.duplicate("a", 40)
    branch = "symphony/design/GH-12/revision"
    api = fn
      "blobs", %{encoding: "base64", content: content} ->
        assert Base.decode64!(content) == "png fixture"
        {:ok, %{"sha" => "blob"}}
      "trees", %{tree: [%{path: "option-a.png", sha: "blob", type: "blob"}]} ->
        {:ok, %{"sha" => "tree"}}
      "commits", %{parents: [], tree: "tree"} ->
        {:ok, %{"sha" => commit}}
      "refs", %{ref: ref, sha: ^commit} ->
        assert ref == "refs/heads/" <> branch
        {:ok, %{"ref" => ref}}
    end
    assert {:ok, [url]} = Adapter.publish_design_images(@scope["repo"], branch, [{"option-a.png", "png fixture"}], api)
    assert url == "https://raw.githubusercontent.com/#{@scope["repo"]}/#{commit}/option-a.png"
    assert String.contains?(Adapter.design_comment([url]), "![SwiftUI prototype option A](#{url})")
    assert Adapter.publish_design_images(@scope["repo"], branch, [{"option-a.png", "png fixture"}], fn _, _ -> :error end) ==
      {:error, :design_images_not_published}
  end

end

defmodule SymphonyElixir.GitHubProjects.PRRepairTest do
  use ExUnit.Case, async: true
  alias SymphonyElixir.GitHubProjects.PRRepair

  @head String.duplicate("a", 40)
  @previous String.duplicate("b", 40)
  @owner %{"__typename" => "User", "databaseId" => 1530227, "login" => "luisaugusto"}
  @codex %{"__typename" => "Bot", "databaseId" => 199175422, "login" => "chatgpt-codex-connector"}
  @claude %{"__typename" => "Bot", "databaseId" => 209825114, "login" => "claude"}
  test "Ready routes only a unique, verifiable linked Symphony PR" do
    pr = %{"id" => "PR_37", "number" => 37, "state" => "OPEN", "headRefName" => "symphony/GH-22",
      "baseRefName" => "main", "headRefOid" => @head, "isCrossRepository" => false, "isDraft" => false,
      "mergeable" => "MERGEABLE", "closingIssuesReferences" => %{"pageInfo" => %{"hasNextPage" => false},
      "nodes" => [%{"number" => 22, "repository" => %{"nameWithOwner" => "luisaugusto/tabletop-ledger"}}]}}
    linked = %{"id" => "PR_37", "state" => "OPEN"}
    assert :no_pr = PRRepair.classify_ready_pr(ready_index([], []), 22)
    assert {:ok, %{pr: 37, head: @head, base: @previous}} =
      PRRepair.classify_ready_pr(ready_index([linked], [pr]), 22)
    assert {:ok, _} =
      PRRepair.classify_ready_pr(ready_index([linked], [%{pr | "mergeable" => "CONFLICTING"}]), 22)
    for bad <- [%{pr | "isCrossRepository" => true}, %{pr | "isDraft" => true},
                %{pr | "headRefName" => "someone/else"}, %{pr | "baseRefName" => "other"}] do
      assert {:error, :unconfirmed_existing_pr} = PRRepair.classify_ready_pr(ready_index([linked], [bad]), 22)
    end
    assert {:error, :unconfirmed_existing_pr} = PRRepair.classify_ready_pr(ready_index([linked], []), 22)
    assert {:error, :unconfirmed_existing_pr} = PRRepair.classify_ready_pr(ready_index([], [pr]), 22)
    assert {:error, :unconfirmed_existing_pr} =
      PRRepair.classify_ready_pr(ready_index([linked, %{linked | "id" => "PR_38"}], [pr]), 22)
    assert {:error, :unknown_mergeability} =
      PRRepair.classify_ready_pr(ready_index([linked], [%{pr | "mergeable" => "UNKNOWN"}]), 22)
    truncated = put_in(ready_index([], []), ["repository", "pullRequests", "pageInfo", "hasNextPage"], true)
    assert {:error, :pr_lookup_failed} = PRRepair.classify_ready_pr(truncated, 22)
    assert {:error, :pr_lookup_failed} = PRRepair.classify_ready_pr(%{}, 22)
  end

  defp ready_index(links, branches) do
    %{"repository" => %{"ref" => %{"target" => %{"oid" => @previous}},
      "issue" => %{"closedByPullRequestsReferences" => %{"nodes" => links, "pageInfo" => %{"hasNextPage" => false}}},
      "pullRequests" => %{"nodes" => branches, "pageInfo" => %{"hasNextPage" => false}}}}
  end

  test "Ready protects dirty and divergent workspaces without changing them" do
    root = Path.join(System.tmp_dir!(), "ready-workspace-#{System.unique_integer([:positive])}")
    File.mkdir!(root)
    on_exit(fn -> File.rm_rf!(root) end)
    workspace = Path.join(root, "GH-22")
    plan = %{head: @head, branch: "symphony/GH-22"}
    assert :ok = PRRepair.ready_workspace(workspace, plan, fn _, _ -> flunk("unexpected fetch") end)
    File.mkdir!(workspace)
    assert {:error, :unpublished_workspace} = PRRepair.ready_workspace(workspace, plan)
    assert {_, 0} = System.cmd("git", ["init", "-q"], cd: workspace)
    File.write!(Path.join(workspace, "work.txt"), "published")
    assert {_, 0} = System.cmd("git", ["add", "work.txt"], cd: workspace)
    assert {_, 0} = System.cmd("git", ["-c", "user.name=Test", "-c", "user.email=test@example.com",
      "commit", "--no-gpg-sign", "-qm", "fixture"], cd: workspace)
    {sha, 0} = System.cmd("git", ["rev-parse", "HEAD"], cd: workspace)
    sha = String.trim(sha)
    assert :ok = PRRepair.ready_workspace(workspace, %{plan | head: sha}, fn _, _ -> flunk("unexpected fetch") end)
    assert :ok = PRRepair.ready_workspace(workspace, plan, fn local, requested -> local == sha and requested == plan end)
    assert {:error, :unpublished_workspace} = PRRepair.ready_workspace(workspace, plan, fn _, _ -> false end)
    File.write!(Path.join(workspace, "work.txt"), "local edit")
    assert {:error, :unpublished_workspace} =
      PRRepair.ready_workspace(workspace, %{plan | head: sha}, fn _, _ -> flunk("unexpected fetch") end)
    assert File.read!(Path.join(workspace, "work.txt")) == "local edit"
    File.ln_s!(workspace, Path.join(root, "alias"))
    assert {:error, :unpublished_workspace} = PRRepair.ready_workspace(Path.join(root, "alias"), plan)
  end

  test "explicit Ready retry clears only old stop receipts for that attempt" do
    state = %{"handled" => ["fixed"], "bot_rounds" => 2, "stopped" => true,
      "conflict" => true, "pending_handoff" => %{"message" => "old"}}
    assert PRRepair.ready_retry_state(state) == %{"handled" => ["fixed"], "bot_rounds" => 2}
  end

  test "an idle Ready retry retires the persisted handoff without resetting history" do
    history = %{"handled" => ["fixed"], "bot_rounds" => 2}
    state = Map.merge(history, %{"pending_handoff" => %{"message" => "obsolete"}, "stopped" => true})
    save = fn updated -> send(self(), {:saved, updated}) end

    assert :idle = PRRepair.finish_idle_ready_retry(:idle, state, fn -> state end, save)
    assert_received {:saved, ^history}

    changed = Map.put(state, "pending_handoff", %{"message" => "new report"})
    assert :idle = PRRepair.finish_idle_ready_retry(:idle, state, fn -> changed end, save)
    refute_received {:saved, _}

    assert :unavailable = PRRepair.finish_idle_ready_retry(:unavailable, state, fn -> state end, save)
    assert {:ok, %{pr: 37}} ==
      PRRepair.finish_idle_ready_retry({:ok, %{pr: 37}}, state, fn -> state end, save)
    refute_received {:saved, _}
  end

  defp node(id, actor, text, commit \\ @head) do
    %{"id" => id, "author" => actor, "body" => text, "commit" => %{"oid" => commit}}
  end
  defp thread(id, resolved, comments) do
    %{"id" => id, "path" => "GameJournal/App.swift", "isResolved" => resolved,
      "comments" => %{"nodes" => comments}}
  end

  test "only an unambiguous same-repository linked branch can be repaired" do
    issue = %{"number" => 25, "repository" => %{"nameWithOwner" => "luisaugusto/tabletop-ledger"}}
    pr = %{"id" => "PR_36", "number" => 36, "headRefName" => "symphony/GH-25", "headRefOid" => @head,
      "isCrossRepository" => false, "isDraft" => false, "closingIssuesReferences" => %{"nodes" => [issue]}}
    assert PRRepair.linked?(pr, 25)
    refute PRRepair.linked?(%{pr | "headRefName" => "main"}, 25)
    refute PRRepair.linked?(%{pr | "isCrossRepository" => true}, 25)
    refute PRRepair.linked?(%{pr | "isDraft" => true}, 25)
    refute PRRepair.linked?(pr, 24)
    refute PRRepair.linked?(put_in(pr, ["closingIssuesReferences", "nodes"], [issue, %{issue | "number" => 26}]), 25)
  end

  test "owner ordinary and inline feedback and actual review bots are read; spoofed, settled and stale reviews are not" do
    whole = node("owner", @owner, "Please fix the label", @previous)
    inline = node("inline", @owner, "Also update the test", @previous)
    codex = node("codex", @codex, "Consider empty state")
    claude = node("claude", @claude, "Missing case")
    spoof = node("spoof", %{@claude | "databaseId" => 42}, "This is not Claude")
    bot_clone = node("clone", %{@claude | "__typename" => "User"}, "Nor is this")
    echo = node("echo", @owner, "<!-- tabletop-symphony-pr-repair:v1 -->\nDone")
    old = node("stale", @codex, "Old review", @previous)
    data = %{"comments" => %{"nodes" => [whole, claude, spoof, bot_clone, echo]},
      "reviews" => %{"nodes" => [codex, old]},
      "reviewThreads" => %{"nodes" => [thread("P", false, [inline]),
        thread("R", true, [node("resolved", @owner, "Resolved")])]}}
    feedback = PRRepair.feedback(data, @head, [])
    assert Enum.map(feedback, & &1.body) |> Enum.sort() ==
      Enum.sort(["Please fix the label", "Also update the test", "Consider empty state", "Missing case"])
    assert Enum.find(feedback, &(&1.body == inline["body"])).thread == "P"
    assert PRRepair.feedback(data, @head, Enum.map(feedback, & &1.key)) == []
    assert %{owner: true} = hd(feedback)
  end

  test "Codex clean summary does not dispatch repair but actionable feedback is retained" do
    clean = %{"status" => "completed", "commit_sha" => @head,
      "has_any_findings" => false, "has_unresolved_findings" => false}
    unrun = Map.new(clean, fn {key, _} -> {key, nil} end)
    summary = fn code, security ->
      "<!-- codex-pull-request-review-summary -->\n<!-- codex-review-state:v1 " <>
        Jason.encode!(%{"code_review" => code, "security_review" => security}) <> " -->"
    end
    clean_summary = summary.(clean, unrun)
    data = fn nodes -> %{"comments" => %{"nodes" => nodes}} end
    assert PRRepair.feedback(data.([node("clean", @codex, clean_summary)]), @head, []) == []

    actionable = %{clean | "has_any_findings" => true, "has_unresolved_findings" => true}
    for {actor, body} <- [
      {@owner, clean_summary},
      {@codex, "Please fix the label"},
      {@codex, summary.(actionable, unrun)},
      {@codex, summary.(clean, actionable)},
      {@codex, summary.(%{clean | "commit_sha" => @previous}, unrun)}
    ] do
      assert [%{body: ^body}] = PRRepair.feedback(data.([node("keep", actor, body)]), @head, [])
    end
  end

  test "repair handoff distinguishes an unknown feedback ID from a missing file" do
    root = Path.join(System.tmp_dir!(), "repair-report-#{System.unique_integer([:positive])}")
    File.mkdir!(root)
    on_exit(fn -> File.rm_rf!(root) end)
    plan = %{feedback: [%{key: "correct-key"}]}
    file = Path.join(root, "SYMPHONY_PR_REPAIR.json")
    assert {:error, :missing_report} == PRRepair.report(root, plan)
    report = %{"status" => "verified", "addressed" => [], "ignored" => ["typo"], "summary" => "Test"}
    File.write!(file, Jason.encode!(report))
    assert {:error, :unknown_feedback_id} == PRRepair.report(root, plan)
    assert File.exists?(file)
    File.write!(file, Jason.encode!(%{report | "ignored" => ["correct-key"]}))
    assert {:ok, %{ids: [], ignored: ["correct-key"]}} = PRRepair.report(root, plan)
    refute File.exists?(file)
  end

  test "automated edits allow the one shared scheme but not automation, scripts, symlinks, or dot files" do
    root = Path.join(System.tmp_dir!(), "repair-paths-#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(root, "GameJournal"))
    on_exit(fn -> File.rm_rf!(root) end)
    File.ln_s!("app.swift", Path.join(root, "GameJournal/link.swift"))
    assert PRRepair.safe_path?("GameJournal/app.swift", root)
    assert PRRepair.safe_path?("Tests/FoundationSources.json", root)
    assert PRRepair.safe_path?("README.md", root)
    assert PRRepair.safe_path?("docs/preview.md", root)
    refute PRRepair.safe_path?("WORKFLOW.md", root)
    refute PRRepair.safe_path?("docs/setup.sh", root)
    refute PRRepair.safe_path?("docs/.hidden/guide.md", root)
    refute PRRepair.safe_path?("scripts/ci/foundation-tests.sh", root)
    assert PRRepair.safe_path?("GameJournal.xcodeproj/project.pbxproj", root)
    assert PRRepair.safe_path?("GameJournal.xcodeproj/xcshareddata/xcschemes/GameJournal.xcscheme", root)
    refute PRRepair.safe_path?("GameJournal.xcodeproj/xcshareddata/xcschemes/Other.xcscheme", root)
    for file <- [".github/workflows/ios.yml", "GameJournal/test.sh", "GameJournal/link.swift",
                 "GameJournal/.git/config", "GameJournal/../main.swift", "GameJournal.xcodeproj/evil.swift"] do
      refute PRRepair.safe_path?(file, root)
    end
  end

  test "manifest merge conflicts reach the worker but runner script conflicts name the guarded file" do
    root = Path.join(System.tmp_dir!(), "repair-manifest-#{System.unique_integer([:positive])}")
    File.mkdir_p!(root)
    on_exit(fn -> File.rm_rf!(root) end)
    git = fn args ->
      assert {out, 0} = System.cmd("/usr/bin/git", ["-c", "user.name=Test", "-c", "user.email=test@example.invalid" | args], cd: root)
      String.trim(out)
    end
    git.(["init", "-qb", "main"])
    manifest = "Tests/FoundationSources.json"
    script = "scripts/ci/foundation-tests.sh"
    commit = fn paths, content ->
      for path <- paths do
        file = Path.join(root, path)
        File.mkdir_p!(Path.dirname(file))
        File.write!(file, content <> "\n")
      end
      git.(["add", "."])
      git.(["commit", "--no-gpg-sign", "-qm", "fixture"])
      git.(["rev-parse", "HEAD"])
    end
    common = commit.([manifest, script], "original")
    base = commit.([manifest, script], "main")
    git.(["checkout", "-qb", "feature", common])
    head = commit.([manifest], "feature")
    plan = %{base: base, head: head, conflict: true, pr: 40, failed_checks: []}
    assert :ok = PRRepair.prepare_merge(root, plan)
    assert git.(["diff", "--name-only", "--diff-filter=U"]) == manifest
    git.(["merge", "--abort"])
    commit.([script], "feature script")
    assert {:error, {:protected_conflict, [^script]}} = PRRepair.prepare_merge(root, plan)
    assert {"Human Input Required", message} =
      PRRepair.handoff_message({:protected_conflict, [script, "../private", "fake\"\n@someone"]}, plan)
    assert message =~ "`scripts/ci/foundation-tests.sh`"
    assert message =~ "2 more omitted"
    refute message =~ "@someone"
    assert message =~ "A comment alone cannot override"
  end

  test "a legacy Foundation source-list conflict migrates additive paths but not shell edits" do
    root = Path.join(System.tmp_dir!(), "repair-legacy-sources-#{System.unique_integer([:positive])}")
    File.mkdir_p!(root)
    on_exit(fn -> File.rm_rf!(root) end)
    git = fn args ->
      assert {out, 0} = System.cmd("/usr/bin/git", ["-c", "user.name=Test", "-c", "user.email=test@example.invalid" | args], cd: root)
      out
    end
    write = fn path, content ->
      file = Path.join(root, path)
      File.mkdir_p!(Path.dirname(file))
      File.write!(file, content)
    end
    commit = fn ->
      git.(["add", "."])
      git.(["commit", "--no-gpg-sign", "-qm", "fixture"])
      String.trim(git.(["rev-parse", "HEAD"]))
    end
    git.(["init", "-qb", "main"])
    script = "scripts/ci/foundation-tests.sh"
    manifest = "Tests/FoundationSources.json"
    prefix = "#!/bin/bash\nset -euo pipefail\n"
    legacy = "run_suite model-tests GameJournal/Models.swift Tests/main.swift\n" <>
      "run_suite store-tests GameJournal/Models.swift GameJournal/Store.swift Tests/StoreTests.swift\n"
    write.(script, prefix <> legacy)
    write.("README.md", "Before both changes\n")
    shared = commit.()
    modern = prefix <> "python3 scripts/ci/foundation_sources.py model-tests\n" <>
      "python3 scripts/ci/foundation_sources.py store-tests\n"
    write.(script, modern)
    write.(manifest, Jason.encode!(%{
      "model-tests" => ["GameJournal/Models.swift", "GameJournal/MainExtra.swift", "Tests/main.swift"],
      "store-tests" => ["GameJournal/Models.swift", "GameJournal/Store.swift", "Tests/StoreTests.swift"]
    }) <> "\n")
    write.("README.md", "Main documentation\n")
    base = commit.()
    git.(["checkout", "-qb", "feature", shared])
    write.("GameJournal/LegacyExtra.swift", "// Fixture\n")
    feature = String.replace(legacy, "Tests/main.swift", "GameJournal/LegacyExtra.swift Tests/main.swift")
    write.(script, prefix <> feature)
    write.("README.md", "Feature documentation\n")
    head = commit.()
    plan = %{base: base, head: head, conflict: true, pr: 40, failed_checks: []}
    assert :ok = PRRepair.prepare_merge(root, plan)
    assert git.(["diff", "--name-only", "--diff-filter=U"]) == "README.md\n"
    assert git.(["show", ":" <> script]) == modern
    assert Jason.decode!(File.read!(Path.join(root, manifest)))["model-tests"] ==
      ["GameJournal/Models.swift", "GameJournal/MainExtra.swift", "GameJournal/LegacyExtra.swift", "Tests/main.swift"]
    git.(["merge", "--abort"])

    for altered <- [
      prefix <> "printf unsafe\n" <> feature,
      prefix <> String.replace(feature, "GameJournal/Models.swift ", "", global: false),
      prefix <> String.replace(feature, "GameJournal/LegacyExtra.swift", "-Xfrontend"),
      prefix <> String.replace(feature, "GameJournal/LegacyExtra.swift", "Tests/NotThere.swift")
    ] do
      write.(script, altered)
      altered_head = commit.()
      assert {:error, {:protected_conflict, [^script]}} =
        PRRepair.prepare_merge(root, %{plan | head: altered_head})
      assert git.(["diff", "--name-only", "--diff-filter=U"]) =~ script
      git.(["merge", "--abort"])
    end
  end

  test "a real local conflict keeps both published histories and refuses unapproved edits" do
    root = Path.join(System.tmp_dir!(), "repair-merge-#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(root, "GameJournal"))
    on_exit(fn -> File.rm_rf!(root) end)
    file = Path.join(root, "GameJournal/app.swift")
    git = fn args ->
      assert {out, 0} = System.cmd("/usr/bin/git", ["-c", "user.name=Test", "-c", "user.email=test@example.invalid" | args], cd: root)
      String.trim(out)
    end
    commit = fn body ->
      File.write!(file, body <> "\n")
      git.(["add", "."])
      git.(["commit", "--no-gpg-sign", "-qm", "fixture"])
      git.(["rev-parse", "HEAD"])
    end
    git.(["init", "-qb", "main"])
    common = commit.("// original")
    File.mkdir_p!(Path.join(root, ".github/workflows"))
    inherited = Path.join(root, ".github/workflows/fixture.yml")
    File.write!(inherited, "name: Published on main\n\n")
    base = commit.("// main")
    git.(["checkout", "-qb", "symphony/GH-25", common])
    head = commit.("// feature")
    plan = %{base: base, head: head, conflict: true, pr: 36}
    assert :ok = PRRepair.prepare_merge(root, plan)
    assert git.(["diff", "--name-only", "--diff-filter=U"]) == "GameJournal/app.swift"
    File.write!(file, "// main\n// feature\n")
    protected = Path.join(root, "WORKFLOW.md")
    File.write!(protected, "unrelated")
    assert {:error, :no_verified_patch} = PRRepair.build_repair_commit(root, plan, %{ids: []})
    File.rm!(protected)
    File.write!(file, "// main\n// feature" <> " " <> "\n")
    assert {:error, :repair_diff_check_failed} = PRRepair.build_repair_commit(root, plan, %{ids: []})

    # Recreate the original merge index for a separate clean candidate.
    git.(["merge", "--abort"])
    assert :ok = PRRepair.prepare_merge(root, plan)
    File.write!(file, "// main\n// feature\n")
    assert :ok = PRRepair.build_repair_commit(root, plan, %{ids: []})
    assert File.read!(inherited) == "name: Published on main\n\n"
    assert git.(["show", "-s", "--format=%P"]) == head <> " " <> base
    assert git.(["status", "--porcelain"]) == ""
  end
  test "an omitted thirteenth bot finding remains pending after the batch is handled" do
    reviews = %{"reviews" => %{"nodes" => for(i <- 1..13, do: node("review-#{i}", @codex, "fix #{i}"))}}
    feedback = PRRepair.feedback(reviews, @head, [])
    plan = PRRepair.batch_feedback(feedback)
    reported = Enum.map(plan.feedback, & &1.key)
    assert length(reported) == 12
    assert PRRepair.unhandled_keys(plan.pending_keys, reported) == [List.last(feedback).key]
    assert PRRepair.feedback(reviews, @previous, []) == []
  end

  test "repair comments explain failed CI without inventing a product choice" do
    name = "Tests and 70% app coverage"
    nodes = [
      %{"name" => name, "conclusion" => "SUCCESS", "startedAt" => "2026-12-10T19:00:00Z"},
      %{"name" => name, "conclusion" => "FAILURE", "startedAt" => "2026-12-10T20:00:00Z"},
      %{"name" => "@unknown", "conclusion" => "FAILURE"},
      %{"name" => "Analyze (swift)", "conclusion" => "CANCELLED"}
    ]
    detail = %{"commits" => %{"nodes" => [%{"commit" => %{"oid" => @head,
      "statusCheckRollup" => %{"contexts" => %{"nodes" => nodes}}}}]}}
    assert PRRepair.failed_checks(detail, @previous) == []
    assert PRRepair.failed_checks(detail, @head) == [name]
    assert PRRepair.failed_checks(put_in(detail, ["commits", "nodes"],
       [%{"commit" => %{"oid" => @head, "statusCheckRollup" => nil}}]), @head) == []
    assert {"Human Input Required", message} = PRRepair.handoff_message(:input, %{pr: 57, failed_checks: [name]})
    assert message =~ name
    assert message =~ "/pull/57/checks"
    assert message =~ "failing test name and assertion"
    refute message =~ "@unknown"
  end

  test "local compile handoff carries a context line but no raw Mac log" do
    output = "/Users/private diagnostic secret\n" <>
      "TABLETOP_REPAIR_DIAGNOSTIC /Users/private.swift:20 swift-compiler-error\n" <>
      "TABLETOP_REPAIR_DIAGNOSTIC Tests/iOS/ApplicationTests.swift:323 inaccessible-setter"
    diagnostic = PRRepair.compile_diagnostic(output)
    assert {"Blocked", message} =
      PRRepair.handoff_message({:xcode_failed, diagnostic}, %{pr: 37, failed_checks: []})
    assert message =~ "Tests/iOS/ApplicationTests.swift:323"
    assert message =~ "inaccessible setter"
    refute message =~ "secret"
    refute message =~ "/Users/"
  end

  test "a failed board mutation preserves its queued handoff for a later retry" do
    state = %{"handled" => ["fixed"], "pending_handoff" => %{"status" => "Human Input Required",
      "message" => "One finding remains", "receipt" => "This batch was partially fixed"}}
    save = fn updated -> send(self(), {:saved, updated}) end
    post = fn receipt -> send(self(), {:receipt, receipt}) end
    assert {:error, :transient} = PRRepair.complete_handoff(state, fn _, _ -> {:error, :transient} end, save, post)
    refute_received {:saved, _}
    refute_received {:receipt, _}

    retry = fn status, note ->
      assert status == "Human Input Required"
      assert note == "One finding remains"
      :ok
    end
    assert :ok = PRRepair.complete_handoff(state, retry, save, post)
    assert_received {:saved, %{"handled" => ["fixed"]} = saved}
    refute Map.has_key?(saved, "pending_handoff")
    assert_received {:receipt, "This batch was partially fixed"}
  end

  test "repair scratch is unique and inside the configured workspace root" do
    root = Path.join(System.tmp_dir!(), "repair-root-#{System.unique_integer([:positive])}")
    one = PRRepair.scratch_path(root)
    two = PRRepair.scratch_path(root)
    assert Path.dirname(one) == root
    assert Path.dirname(two) == root
    assert one != two
    assert String.starts_with?(Path.basename(one), ".pr-repair-")
  end

  test "old stop receipts cannot suppress retries after the workspace fix" do
    stop = [@head, @previous, ["finding"]]
    refute PRRepair.stop_record?(%{"stopped" => stop}, "stopped", stop)
    refute PRRepair.stop_record?(%{"stopped" => stop, "stop_version" => 3}, "stopped", stop)
    assert PRRepair.stop_record?(%{"stopped" => stop, "stop_version" => 4}, "stopped", stop)
    refute PRRepair.stop_record?(%{"stopped" => stop, "stop_version" => 4}, "stopped", [@previous, @head, []])
  end

  test "shared scheme permits an ordinary test target but refuses execution and external references" do
    path = Path.join(System.tmp_dir!(), "repair-scheme-#{System.unique_integer([:positive])}.xcscheme")
    on_exit(fn -> File.rm(path) end)
    scheme = """
    <Scheme version="1.7"><TestAction buildConfiguration="Debug">
    <Testables><TestableReference skipped="NO">
    <BuildableReference BlueprintIdentifier="E00000000000000000000010" ReferencedContainer="container:GameJournal.xcodeproj"/>
    </TestableReference></Testables></TestAction></Scheme>
    """
    check = fn xml ->
      File.write!(path, xml)
      PRRepair.safe_scheme?(path)
    end
    assert check.(scheme)
    refute check.(String.replace(scheme, "<Testables>", "<PreActions><ExecutionAction/></PreActions><Testables>"))
    refute check.(String.replace(scheme, "container:GameJournal.xcodeproj", "container:../Other.xcodeproj"))
    refute check.(String.replace(scheme, "<TestAction ", "<TestAction customWorkingDirectory=\"/tmp\" "))
    refute check.("<!DOCTYPE Scheme SYSTEM \"file:///tmp/scheme.dtd\">" <> scheme)
    fixture = ~s(<EnvironmentVariables><EnvironmentVariable key="TABLETOP_LEDGER_TEST_JOURNAL" value="temporary" isEnabled="YES"/></EnvironmentVariables>)
    assert check.(String.replace(scheme, "</TestAction>", fixture <> "</TestAction>"))
    refute check.(String.replace(scheme, "</TestAction>", String.replace(fixture, "TABLETOP_LEDGER_TEST_JOURNAL", "PATH") <> "</TestAction>"))
    refute check.(scheme <> "<")
  end

  test "host verification stages ordinary files only and refuses links or unmerged entries" do
    regular = "100644 abc 0\tGameJournal/Foo.swift\0"
    executable = "100755 abc 0\tTests/script.py\0"
    assert {:ok, ["GameJournal/Foo.swift"]} = PRRepair.verification_files(regular <> executable)
    assert {:error, :unsafe_local_verification} = PRRepair.verification_files(regular <> "120000 abc 0\tTests/link.swift\0")
    assert {:error, :unsafe_local_verification} = PRRepair.verification_files("100644 abc 1\tTests/conflict.swift\0")
  end

  test "long native tests send progress while awaiting the same task" do
    caller = self()
    task = Task.async(fn ->
      receive do
        :finish -> :ok
      end
    end)
    heartbeat = fn -> send(caller, :repair_verification_running) end
    send(task.pid, :finish)
    assert :ok = PRRepair.await_host_test(task, heartbeat, 1)
    assert_received :repair_verification_running
  end
end
