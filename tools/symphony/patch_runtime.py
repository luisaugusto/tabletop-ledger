#!/usr/bin/env python3
"""Install the Projects adapter at the pinned upstream integration points."""
from pathlib import Path
import shutil
import sys

root = Path(sys.argv[1])
own = Path(__file__).resolve().parent

def edit(file, old, new):
    original = file.read_text()
    if original.count(old) != 1:
        raise RuntimeError(f"Unexpected upstream integration point: {file}")
    file.write_text(original.replace(old, new))

lib = root / "lib/symphony_elixir"
(lib / "github_projects").mkdir(exist_ok=True)
shutil.copyfile(own / "projects_adapter.ex", lib / "github_projects/adapter.ex")
shutil.copyfile(own / "pr_repair.ex", lib / "github_projects/pr_repair.ex")
(root / "priv").mkdir(exist_ok=True)
shutil.copyfile(own / "pr_repair_ci.py", root / "priv/pr_repair_ci.py")
shutil.copyfile(own / "pr_repair_codex.py", root / "priv/pr_repair_codex.py")
shutil.copyfile(own / "pr_repair_scheme.py", root / "priv/pr_repair_scheme.py")
shutil.copyfile(own / "local-simulator-test", root / "priv/local-simulator-test")
edit(lib / "codex/app_server.ex",
     'start_port(expanded_workspace, worker_host, dynamic_tool_binding) do',
     'start_port(expanded_workspace, worker_host, dynamic_tool_binding, Keyword.get(opts, :pr_repair, false)) do')
edit(lib / "codex/app_server.ex", 'defp start_port(workspace, nil, dynamic_tool_binding) do',
     'defp start_port(workspace, nil, dynamic_tool_binding, pr_repair) do')
edit(lib / "codex/app_server.ex", 'local_launch_command(dynamic_tool_binding))',
     'local_launch_command(dynamic_tool_binding, pr_repair))')
edit(lib / "codex/app_server.ex", 'defp start_port(workspace, worker_host, dynamic_tool_binding) when is_binary(worker_host) do',
     'defp start_port(workspace, worker_host, dynamic_tool_binding, false) when is_binary(worker_host) do')
edit(lib / "codex/app_server.ex", '  defp local_launch_command(dynamic_tool_binding) do', """  defp local_launch_command(dynamic_tool_binding, true) do
    [
      tracker_secret_unset_command(dynamic_tool_binding),
      "exec python3 -c #{shell_escape(SymphonyElixir.GitHubProjects.PRRepair.codex_launcher_source())}"
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" && ")
  end

  defp local_launch_command(dynamic_tool_binding, false) do""")

edit(lib / "codex/app_server.ex",
     'session_policies(expanded_workspace, worker_host),',
     'selected_session_policies(expanded_workspace, worker_host, Keyword.get(opts, :pr_repair, false)),')
edit(lib / "codex/app_server.ex",
     'auto_approve_requests: session_policies.approval_policy == "never",',
     'auto_approve_requests: not Keyword.get(opts, :pr_repair, false) and session_policies.approval_policy == "never",')
edit(lib / "codex/app_server.ex", '  defp session_policies(workspace, nil) do', """  defp selected_session_policies(workspace, nil, true) do
    {:ok, %{approval_policy: "never", thread_sandbox: "workspace-write",
      turn_sandbox_policy: %{"type" => "workspaceWrite", "writableRoots" => [workspace],
        "networkAccess" => false, "excludeTmpdirEnvVar" => true, "excludeSlashTmp" => true}}}
  end
  defp selected_session_policies(_workspace, _remote, true), do: {:error, :remote_repair_not_supported}
  defp selected_session_policies(workspace, host, false), do: session_policies(workspace, host)

  defp session_policies(workspace, nil) do""")
edit(lib / "agent_runner.ex",
     '  defp run_on_worker_host(issue, codex_update_recipient, opts, worker_host) do',
     """  defp run_on_worker_host(%Issue{native_ref: %{"pr_repair" => _}} = issue, recipient, _opts, nil) do
    adapter = SymphonyElixir.GitHubProjects.Adapter
    repair = SymphonyElixir.GitHubProjects.PRRepair
    repair.run(issue, fn workspace, task, prompt ->
      with {:ok, session} <- AppServer.start_session(workspace, pr_repair: true) do
        try do
          case AppServer.run_turn(session, prompt, task, on_message: codex_message_handler(recipient, task)) do
            {:ok, _} -> :ok
            {:error, _} -> {:error, :repair_turn_failed}
          end
        after
          AppServer.stop_session(session)
        end
      else
        {:error, {:invalid_workspace_cwd, _, _, _}} -> {:error, :repair_workspace_rejected}
        {:error, _} -> {:error, :repair_worker_start_failed}
      end
    end, fn -> adapter.in_review?(issue) end,
    fn status, note -> adapter.repair_handoff(issue, status, note) end,
    fn ->
      send_codex_update(recipient, issue, %{event: :local_verification, timestamp: DateTime.utc_now(),
        payload: "Running local Xcode and Simulator tests"})
    end)
  end
  defp run_on_worker_host(%Issue{native_ref: %{"pr_repair" => _}}, _, _, _), do: {:error, :remote_repair_not_supported}

  defp run_on_worker_host(issue, codex_update_recipient, opts, worker_host) do
    if Config.settings!().tracker.kind == "github_projects" do
      case SymphonyElixir.GitHubProjects.Adapter.ready_preflight(issue, worker_host) do
        :normal -> run_normal_workspace(issue, codex_update_recipient, opts, worker_host)
        {:repair, review_issue} -> run_on_worker_host(review_issue, codex_update_recipient, opts, worker_host)
        :stop -> :ok
        {:error, _} = error -> error
      end
    else
      run_normal_workspace(issue, codex_update_recipient, opts, worker_host)
    end
  end

  defp run_normal_workspace(issue, codex_update_recipient, opts, worker_host) do""")
shutil.copyfile(own / "pr_repair_smoke.ex", lib / "github_projects/pr_repair_smoke.ex")
edit(lib / "cli.ex", "  def main(args) do", """  def main(["--repair-smoke", workflow]) do
    System.halt(SymphonyElixir.GitHubProjects.PRRepairSmoke.run(workflow))
  end

  def main(args) do""")
edit(lib / "tracker.ex", '    "github" => SymphonyElixir.GitHub.Adapter,',
     '    "github" => SymphonyElixir.GitHub.Adapter,\n    "github_projects" => SymphonyElixir.GitHubProjects.Adapter,')
edit(lib / "agent_runner.ex", """          with :ok <- Workspace.run_before_run_hook(workspace, issue, worker_host) do
            run_codex_turns(workspace, issue, codex_update_recipient, opts, worker_host)
          end""", """          with :ok <- Workspace.run_before_run_hook(workspace, issue, worker_host) do
            if Config.settings!().tracker.kind == "github_projects" do
              run_projects_turn(workspace, issue, codex_update_recipient, opts, worker_host)
            else
              run_codex_turns(workspace, issue, codex_update_recipient, opts, worker_host)
            end
          end""")
edit(lib / "agent_runner.ex", '  defp codex_message_handler(recipient, issue) do', """  defp run_projects_turn(workspace, issue, recipient, opts, worker_host) do
    adapter = SymphonyElixir.GitHubProjects.Adapter

    safe_turn = fn cwd, task ->
      try do
        run_codex_turns(cwd, task, recipient, Keyword.put(opts, :max_turns, 1), worker_host)
      rescue
        _ -> {:error, :worker_exception}
      end
    end

    with {:ok, design_issue} <- adapter.claim(issue),
         {:ok, outcome} <- run_projects_design(adapter, design_issue, workspace, safe_turn) do
      case outcome do
        :waiting -> :ok
        coding_issue ->
          result = with :ok <- adapter.clear_handoff(workspace), do: safe_turn.(workspace, coding_issue)
          case adapter.finish(coding_issue, workspace, result) do
            :ok -> result
            {:error, :card_status_changed} -> result
            {:error, reason} -> {:error, {:project_handoff_failed, reason}}
          end
      end
    else
      {:error, :card_status_changed} -> :ok
      error -> error
    end
  end

  defp run_projects_design(adapter, issue, workspace, run) do
    if issue.native_ref["awaiting_design_feedback"] do
      adapter.finish_design(issue, nil, :waiting)
    else
      case adapter.design_workspace(workspace) do
        {:ok, scratch} -> adapter.finish_design(issue, scratch, run.(scratch, issue))
        error -> adapter.finish_design(issue, nil, error)
      end
    end
  end

  defp codex_message_handler(recipient, issue) do""")
shutil.copyfile(own / "projects_adapter_test.exs", root / "test/github_projects_adapter_test.exs")

shutil.copyfile(own / "test-ticket", root / "priv/test-ticket")
