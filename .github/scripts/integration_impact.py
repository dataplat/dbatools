"""Filter a feature push using the calling workflow's own paths list."""

import os
import subprocess
from pathlib import Path

import yaml


def changed_paths(base, paths):
    # Include both sides of renames. Use Git globs so * stays within a directory and ** can cross directories.
    diff = subprocess.check_output([
        "git", "diff", "--name-only", "--no-renames", "-z", base, "HEAD", "--",
        *(":(glob)" + path for path in paths),
    ])
    return set(diff.split(b"\0")) - {b""}


def impacted(workflow, default_branch, before):
    paths = yaml.load(workflow.read_text(), Loader=yaml.BaseLoader)["on"]["push"]["paths"]
    try:
        # A merge from development changes files relative to the old tip, but
        # those files already match the merge base. Keep conflict resolutions.
        base = subprocess.check_output(
            ["git", "merge-base", "HEAD", "refs/remotes/origin/" + default_branch],
            text=True,
        ).strip()
        changes = changed_paths(base, paths)
        # A new branch has no previous tip. Otherwise also exclude work from
        # earlier pushes on this branch that this push didn't touch.
        if before != "0" * 40:
            changes &= changed_paths(before, paths)
        return bool(changes)
    except subprocess.CalledProcessError:
        # A force push can leave the old tip unreachable in a fresh checkout.
        print("::warning::Could not compare push revisions. Running the suite.")
        return True


if __name__ == "__main__":
    result = impacted(
        Path(".github/workflows") / os.environ["WORKFLOW"],
        os.environ["DEFAULT_BRANCH"],
        os.environ["BEFORE"],
    )
    print(f"Branch changes affect {os.environ['WORKFLOW']}: {result}")
    with open(os.environ["GITHUB_OUTPUT"], "a") as output:
        print(f"impacted={str(result).lower()}", file=output)
