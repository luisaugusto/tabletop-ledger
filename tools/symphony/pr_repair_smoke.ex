defmodule SymphonyElixir.GitHubProjects.PRRepairSmoke do
  @moduledoc false
  require Logger
  alias SymphonyElixir.{Codex.AppServer, GitHubProjects.PRRepair, Workflow}

  def run(workflow) do
    Logger.configure(level: :warning)
    # This is an isolated, packaged-binary preflight, not an orchestrator run.
    # It never reads the GitHub token store or calls the tracker.
    System.put_env("TABLETOP_PROJECT_TOKEN", "repair-smoke-does-not-call-github")
    root = PRRepair.scratch_path(System.tmp_dir!())

    case File.mkdir(root) do
      :ok ->
        try do
          verify(root, workflow)
          IO.puts("Packaged repair preflight passed: sandboxed Codex startup and both scheme checks. No turn was run.")
          0
        rescue
          _ ->
            IO.puts(:stderr, "Packaged repair preflight failed; no repairs were dispatched.")
            1
        after
          File.rm_rf(root)
        end
      {:error, _} ->
        IO.puts(:stderr, "Could not create the packaged repair preflight workspace.")
        1
    end
  end

  defp verify(root, workflow) do
    source = File.read!(workflow)
    ["  root: " <> _] = Regex.scan(~r/^  root: [^\r\n]+$/m, source) |> List.flatten()
    path = Path.join(root, "WORKFLOW.md")
    workspaces = Path.join(root, "workspaces")
    File.mkdir!(workspaces)
    File.write!(path, Regex.replace(~r/^  root: [^\r\n]+$/m, source, "  root: " <> workspaces))
    :ok = Workflow.set_workflow_file_path(path)
    {:ok, _} = Application.ensure_all_started(:req)
    scratch = PRRepair.scratch_path(workspaces)
    File.mkdir!(scratch)

    scheme = Path.join(scratch, "GameJournal.xcscheme")
    File.write!(scheme, "<Scheme><TestAction buildConfiguration=\"Debug\"><Testables/></TestAction></Scheme>")
    true = PRRepair.safe_scheme?(scheme)
    File.write!(scheme, "<Scheme><TestAction><PreActions><ExecutionAction/></PreActions></TestAction></Scheme>")
    false = PRRepair.safe_scheme?(scheme)

    {:ok, session} = AppServer.start_session(scratch, pr_repair: true)
    try do
      "workspace-write" = session.thread_sandbox
      false = session.turn_sandbox_policy["networkAccess"]
      false = session.auto_approve_requests
    after
      AppServer.stop_session(session)
    end
  end
end
