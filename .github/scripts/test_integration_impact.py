"""Exercise the actual workflow paths with a local development and feature branch."""

import os
import subprocess
import tempfile
import unittest
from pathlib import Path

import yaml

from integration_impact import impacted


WORKFLOWS = Path(__file__).resolve().parents[1] / "workflows"
LOCALDB = "integration-tests-localdb.yml"
S3 = "integration-tests-s3.yml"
EXTERNAL = "integration-tests-external-table.yml"
AZURE = "azure-migration-tests.yml"
GALLERY = "gallery.yml"
CORE = "integration-tests.yml"
IMPORT = "xplat-import.yml"
SUITES = {LOCALDB, S3, EXTERNAL, AZURE, GALLERY, CORE, IMPORT}


def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()


def commit(*paths):
    for name in paths:
        path = Path(name)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(name)
    git("add", ".")
    git("commit", "-qm", "Change test inputs")
    return git("rev-parse", "HEAD")


class IntegrationImpact(unittest.TestCase):
    def setUp(self):
        repo = tempfile.TemporaryDirectory()
        self.addCleanup(repo.cleanup)
        self.addCleanup(os.chdir, Path.cwd())
        os.chdir(repo.name)
        git("init", "-q", "-b", "development")
        git("config", "user.email", "ci@example.invalid")
        git("config", "user.name", "CI")
        self.base = commit("public/Read-DbaBackupHeader.ps1")
        git("branch", "feature")
        upstream = commit(
            "public/Get-DbaLocalDbInstance.ps1",
            "public/Restore-DbaDatabase.ps1",
            ".github/docker/minio/Dockerfile",
            "public/Start-DbaAzMigration.ps1",
            ".github/scripts/gh-actions.ps1",
        )
        git("update-ref", "refs/remotes/origin/development", upstream)
        git("switch", "-q", "feature")

    def selected(self, before):
        return {name for name in SUITES if impacted(WORKFLOWS / name, "development", before)}

    def test_sync_does_not_repeat_upstream_or_earlier_feature_work(self):
        before = commit("public/Sync-DbaLoginPermission.ps1", "public/Backup-DbaDatabase.ps1")
        self.assertEqual(self.selected(self.base), {S3, CORE, IMPORT})
        git("merge", "-q", "--no-edit", "development")
        self.assertEqual(self.selected(before), set())

    def test_only_selected_jobs_can_cancel_or_replace_earlier_work(self):
        # A sync starts the workflow while the feature push can still be running.
        # Even with cancellation disabled, workflow concurrency replaces pending runs.
        groups = set()
        for name in SUITES:
            config = yaml.load((WORKFLOWS / name).read_text(), Loader=yaml.BaseLoader)
            self.assertNotIn("concurrency", config, name)
            self.assertNotIn("concurrency", config["jobs"]["impact"], name)
            for job_id, job in config["jobs"].items():
                if job_id == "impact":
                    continue
                with self.subTest(workflow=name, job=job_id):
                    self.assertEqual(job["needs"], "impact")
                    self.assertIn("needs.impact.outputs.impacted == 'true'", job["if"])
                    policy = job["concurrency"]
                    group = policy["group"]
                    self.assertIn("${{ github.ref }}", group)
                    for axis in job.get("strategy", {}).get("matrix", {}):
                        self.assertIn("${{ matrix." + axis + " }}", group)
                    self.assertNotIn(group, groups)
                    groups.add(group)
                    cancel = "false" if name in {CORE, AZURE} else "true"
                    self.assertEqual(policy["cancel-in-progress"], cancel)

    def test_same_push_includes_feature_edit_and_upstream_merge(self):
        before = commit("docs/change.md")
        commit("private/functions/Initialize-LocalDbApi.ps1")
        git("merge", "-q", "--no-edit", "development")
        self.assertEqual(self.selected(before), {LOCALDB, CORE, IMPORT})

    def test_localdb_install_test_change(self):
        commit("tests/Install-DbaLocalDb.Tests.ps1")
        self.assertEqual(self.selected(self.base), {LOCALDB})

    def test_database_operations_used_by_azure_migration(self):
        for command in ("Connect-DbaInstance", "Get-DbaDatabase", "Remove-DbaDatabase"):
            with self.subTest(command=command):
                before = git("rev-parse", "HEAD")
                commit(f"public/{command}.ps1")
                expected = {AZURE, CORE, IMPORT}
                if command == "Connect-DbaInstance":
                    expected.add(LOCALDB)
                self.assertEqual(self.selected(before), expected)

    def test_new_branch_with_shared_minio_change(self):
        commit(".github/scripts/Build-MinioCiImage.sh")
        self.assertEqual(self.selected("0" * 40), {S3, EXTERNAL})

    def test_merge_with_branch_specific_resolution(self):
        before = commit("docs/change.md")
        git("merge", "-q", "--no-commit", "development")
        Path(".github/docker/minio/Dockerfile").write_text("branch version")
        git("commit", "-qam", "Resolve MinIO image on feature branch")
        self.assertEqual(self.selected(before), {S3, EXTERNAL})

    def test_rename_out_of_watched_paths(self):
        git("mv", "public/Read-DbaBackupHeader.ps1", "old.ps1")
        git("commit", "-qm", "Rename backup reader")
        self.assertEqual(self.selected(self.base), {S3, CORE, IMPORT})

    def test_changes_to_unrelated_test(self):
        commit("tests/Get-DbaLogin.Tests.ps1")
        self.assertEqual(self.selected(self.base), set())

    def test_shared_library_change(self):
        commit(".github/dbatools-library-version.json")
        self.assertEqual(self.selected(self.base), SUITES)

    def test_workflow_paths(self):
        for name in SUITES:
            with self.subTest(workflow=name):
                config = yaml.load((WORKFLOWS / name).read_text(), Loader=yaml.BaseLoader)
                events = config["on"]
                paths = events["push"]["paths"]
                self.assertEqual(config["jobs"]["impact"]["with"]["workflow"], name)
                self.assertIn(".github/workflows/" + name, paths)
                if "pull_request" in events:
                    self.assertEqual(paths, events["pull_request"]["paths"])
                for pattern in paths:
                    self.assertTrue(any(WORKFLOWS.parents[1].glob(pattern)), pattern)


if __name__ == "__main__":
    unittest.main()
