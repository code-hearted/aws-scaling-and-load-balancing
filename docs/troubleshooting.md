# Troubleshooting

Errors hit while building and testing this project, and how each was resolved. For general checks when something goes wrong, see [runbook step 5](runbook.md#5-troubleshoot).

## 1. Terraform couldn't find AWS credentials

**Error:** `terraform plan` failed with `No valid credential sources found`, even though `aws login` had succeeded and the AWS CLI worked.

**Cause:** the lock file pinned AWS provider 5.100.0. Provider versions before 6.22.1 don't read the credential cache that `aws login` writes, so Terraform found no credentials.

**Fix:** widened the constraint in `versions.tf` to `~> 6.75` and regenerated `.terraform.lock.hcl` for provider 6.75.0, then ran `terraform init` again.

## 2. Web page didn't load, and Session Manager wasn't available

**Error:** after an apply, the page didn't load. Session Manager couldn't connect because the instances had no IAM role.

**Cause:** the design has no SSH, no instance profile and no NAT, so there was no way onto the instances. The first apply also only builds the image, with no ALB yet, so no page is expected at that stage.

**Fix:** added diagnosis commands that need only the admin profile: `terraform output` to see which stage is deployed, `get-console-output` for the build log, target health and scaling activity. Also added an optional `enable_ssm` setting that creates the instance profile and the VPC endpoints Session Manager needs.

## 3. AMI build failed on a cloud-init flag

**Error:** the AMI build failed, so the build instance stayed running instead of powering itself off.

**Cause:** the user data ran `cloud-init clean --machine-id`. The cloud-init version on Amazon Linux 2023 has no `--machine-id` flag.

**Fix:** replaced it with `cloud-init clean --logs` plus `truncate -s 0 /etc/machine-id`, which has the same effect. Rebuilt with `-replace='aws_instance.ami_build[0]'`.

## 4. Console log was empty after the build finished

**Error:** `get-console-output | grep LAMP_AMI_BUILD` returned nothing, even though the instance had already stopped.

**Cause:** the EC2 console log is accurate but can lag several minutes behind the instance.

**Fix:** the AMI step now waits for `instance-stopped` first, then checks the log without `--latest`. `create-ami.sh` retries every 15 seconds for up to 10 minutes. Creating an image still needs both checks to pass.

## 5. tmux split panes didn't work in Windows Terminal

**Error:** `Ctrl+B` then `%` didn't split the pane, and typing `:split-window -h` at the prompt did nothing.

**Cause:** Windows Terminal can capture `Ctrl+B` before tmux sees it, and `:split-window` only works in tmux command mode.

**Fix:** dropped split panes. The load test now runs in one tmux session that you detach from (`Ctrl+B`, then `d`), with the scaling checks in your normal shell.

> [!TIP]
> Most of these surfaced before any web traffic. Running `fmt`, `validate`, `test` and checking the build log first catches problems while they're cheap to fix.
