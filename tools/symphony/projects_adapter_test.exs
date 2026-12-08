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
