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
    File.write!(Path.join(path, "WORKFLOW.md"), "out of scope")
    cmd.(["add", "WORKFLOW.md"])
    cmd.(["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-qm", "out of scope"])
    refute Adapter.deliverable?(path)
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

  test "allows CI work but does not accept unrelated automation or credentials" do
    assert Adapter.allowed_deliverable_path?(".github/workflows/tests.yaml")
    assert Adapter.allowed_deliverable_path?("scripts/ci/coverage.py")
    assert Adapter.allowed_deliverable_path?("Tests/CoverageTests.swift")
    refute Adapter.allowed_deliverable_path?(".github/workflows/secret.env")
    refute Adapter.allowed_deliverable_path?(".github/actions/unknown/action.yml")
    refute Adapter.allowed_deliverable_path?("WORKFLOW.md")
    refute Adapter.allowed_deliverable_path?("tools/symphony/run")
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

    File.write!(Path.join(path, "WORKFLOW.md"), "Out of scope")
    assert {:error, :git_or_path_check_failed} = Adapter.commit_handoff(path)
    assert git.(["rev-parse", "HEAD"]) == base
    File.rm!(Path.join(path, "WORKFLOW.md"))

    link = Path.join(path, "Tests/link")
    File.ln_s!(Path.join(root, "outside"), link)
    assert {:error, :git_or_path_check_failed} = Adapter.commit_handoff(path)
    File.rm!(link)

    assert :ok = Adapter.commit_handoff(path)
    assert git.(["log", "-1", "--format=%s"]) == "Symphony GH-42"
    assert git.(["diff", "--name-only", base, "HEAD"]) == "Tests/New.swift\nTests/Test.swift"
    assert Adapter.deliverable?(path)
  end

end
