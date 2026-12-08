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
