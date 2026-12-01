#!/bin/bash
# Inside the runner's VM, at login (docs/MAC-RUNNER.md): unpacks GitHub's runner, lets it take one job, and shuts the
# VM down. The host (host.sh) then deletes the VM and starts a fresh copy of the image for the next job.
# Everything comes from the folder the host shares read-only: the runner, the one-job registration (`jitconfig`) and
# the job-started hook. The image itself holds only Xcode and the login item that starts this.
# It runs in the VM's login session, not over ssh: the checks open windows.
set -u
SHARE=$(cd "$(dirname "$0")" && pwd)
exec >> /tmp/greenroom-runner.log 2>&1
# No registration: the image was started to be changed (host.sh image), not to take a job.
[[ -r "$SHARE/jitconfig" ]] || { echo "no jitconfig in $SHARE: not a job's VM"; exit 0; }
jit=$(cat "$SHARE/jitconfig")
mkdir -p "$HOME/actions-runner" && cd "$HOME/actions-runner" || exit 1
tar -xzf "$SHARE/actions-runner.tar.gz" || { echo "the runner did not unpack"; sudo -n /sbin/shutdown -h now; exit 1; }
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
# The hook is run from a copy in the home folder. The runner cannot start one whose path has a space in it, as the
# shared folder's has ("/Volumes/My: No such file or directory"), and a hook that does not start does not stop the
# job: a job the hook was to refuse ran its steps that way. Nothing can rewrite the copy before it runs: this VM
# takes one job, and the hook runs before that job's first step.
if ! install -m 755 "$SHARE/job-started.sh" "$HOME/job-started.sh"; then
  echo "the hook could not be copied: no job is taken without it"; sudo -n /sbin/shutdown -h now; exit 1
fi
export ACTIONS_RUNNER_HOOK_JOB_STARTED="$HOME/job-started.sh"
./run.sh --jitconfig "$jit"
echo "the runner ended with status $?"
sudo -n /sbin/shutdown -h now
