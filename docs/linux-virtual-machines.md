# Running Jobs on a Linux Virtual Machine

Tartelet can run GitHub Actions jobs on an Ubuntu ARM64 guest as well as on macOS. After a virtual machine boots, Tartelet asks the guest for its system and architecture over SSH and picks the matching runner package. A guest that reports anything other than macOS or Linux on ARM64 is shut down before any runner is registered.

Each virtual machine runs one job with an ephemeral runner, shuts down and is deleted. The next job gets a fresh clone of the template.

## Preparing the Template

The template must be a **stopped** Tart virtual machine with **no registered runner**. The steps below start from an Ubuntu ARM64 image. The image name is only an example. Pin the image you qualify by its digest.

```sh
tart clone ghcr.io/cirruslabs/ubuntu:24.04 tartelet-linux
tart run --no-graphics tartelet-linux &
ssh <user>@$(tart ip tartelet-linux)
```

Inside the guest, as the non-root user Tartelet will log in as:

1. Install the tools the start script uses.
   ```sh
   sudo apt-get update
   sudo apt-get install -y bash curl tar gzip ca-certificates
   ```
2. Keep the user's service manager running after SSH disconnects. Tartelet starts the runner as a transient user service and refuses to launch it when lingering is off.
   ```sh
   sudo loginctl enable-linger "$USER"
   ```
3. Allow an unattended power-off. The runner shuts the guest down with `sudo -n shutdown -h now` when it exits.
   ```sh
   echo "$USER ALL=(root) NOPASSWD: $(command -v shutdown)" | sudo tee /etc/sudoers.d/tartelet-shutdown
   sudo chmod 440 /etc/sudoers.d/tartelet-shutdown
   sudo visudo -cf /etc/sudoers.d/tartelet-shutdown
   ```
4. Optionally preinstall the runner, which saves a download on every job. Use the Linux ARM64 package from the [runner releases](https://github.com/actions/runner/releases). Do not run `config.sh`; Tartelet registers a new runner for every job.
   ```sh
   mkdir ~/actions-runner && cd ~/actions-runner
   curl -fsSL -o runner.tar.gz <linux-arm64 package URL>
   tar xzf runner.tar.gz && rm runner.tar.gz
   sudo ./bin/installdependencies.sh
   ```
   Without a preinstalled runner, Tartelet downloads it into `~/actions-runner` on each boot. Install the runner's dependencies (`./bin/installdependencies.sh` in any extracted copy) into the template either way.
5. Optionally add `~/.tartelet/post-boot.sh`, `~/.tartelet/pre-run.sh` and `~/.tartelet/post-run.sh`. They work as they do on macOS.

## Qualifying the Template

Check these before pointing Tartelet at the template:

```sh
uname -s && uname -m                                       # Linux, then aarch64 or arm64
loginctl show-user "$USER" --property=Linger --value       # yes
sudo -n -l "$(command -v shutdown)"                        # prints the shutdown path
ls ~/actions-runner/.runner 2>/dev/null && echo "registered: remove it"
```

Then confirm that a detached job survives logout and that the guest can power itself off:

```sh
systemd-run --user --quiet --collect --service-type=exec /bin/sh -c 'sleep 60; touch ~/survived-logout'
exit
# Reconnect after a minute, check that ~/survived-logout exists, then delete it.
systemd-run --user --quiet --collect --service-type=exec /bin/sh -c 'sleep 5; sudo -n shutdown -h now'
exit
# On the host, `tart run` should return within a few seconds without any prompt.
```

Leave the template stopped. Select it in Tartelet's Virtual Machine settings and set the SSH username and password for its user.

## Routing Jobs

With default labels enabled, a workflow can target the guest with `runs-on: [self-hosted, Linux, ARM64]` plus any label you configured. With default labels disabled, use only the labels you configured. A workflow that asks for `macOS` will not be picked up.

## Notes

- Tartelet passes its cache folder to every virtual machine. A Linux guest only sees it if it mounts the share (`sudo mount -t virtiofs com.apple.virtio-fs.automount /mnt/shared`). The cache is shared between jobs, so leave it unmounted unless your jobs need it.
- If the guest is unsupported, the runner cannot be found or the launch is not confirmed, Tartelet deletes the clone and waits before trying again. The wait doubles after each consecutive failure, up to five minutes.
