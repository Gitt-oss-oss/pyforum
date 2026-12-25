# Report 5. Image Registry, Containerized Deployment and Automatic Deployment (CD)

**Author:** Viacheslav Rudenko\
**Project:** pyforum (Django + PostgreSQL)\
**Repository:** https://github.com/Gitt-oss-oss/pyforum

## 1. Objective

Stop building the application image on the server. Build it once in CI, store it in a registry with versions, let the application server pull the finished image, and make every push to `main` update the server automatically.

## 2. Architecture of the Pipeline

```
git push to main → job test → job docker (build and publish the image to ghcr.io) → job deploy (runs on the VM ol-app)
```

| Job | Runs on | What it does |
| --- | --- | --- |
| `test` | GitHub-hosted runner | Starts PostgreSQL 16, installs the dependencies and runs the 7 tests |
| `docker` | GitHub-hosted runner | Builds the image and publishes it to GitHub Container Registry (ghcr.io) |
| `deploy` | Self-hosted runner on `ol-app` | Pulls the new image, applies the migrations, restarts the application and checks that it answers |

The `docker` and `deploy` jobs run only after a successful `test` job, and only for pushes to `main`, not for pull requests.

## 3. Procedure

### 3.1. Publishing the image to the registry

A `docker` job was added to `.github/workflows/ci.yml`. It logs in to `ghcr.io` with the built-in `GITHUB_TOKEN` (no extra secrets were needed), builds the image and pushes it as `ghcr.io/gitt-oss-oss/pyforum` with two tags: `latest` and a short commit hash.

The virtual machines run on Apple Silicon (`aarch64`), while GitHub’s runners are x86. An image built only for x86 would not start on the VMs, so the image is built for two platforms, `linux/amd64` and `linux/arm64`, using QEMU emulation. The build takes longer, but the same image works on the Mac-hosted VMs and on ordinary servers.

The package is public, so the servers can pull it without logging in. The image contains no secrets: the `.env` file is excluded by `.dockerignore` and is created on the server.

Pulling the image on the VM confirmed that the registry works:

```
podman pull ghcr.io/gitt-oss-oss/pyforum:latest
```

![Package pyforum in ghcr.io](images/r5-package-ghcr.png)

![podman pull of the image from the registry](images/r5-podman-pull.png)

### 3.2. Deploying the container from the registry

The Ansible playbook `app.yml` was changed. It no longer installs Git, clones the repository or builds the image. It now pulls the image from the registry, applies the migrations and starts the container. A run against the existing VM finished with `ok=12, changed=1`, the site answered `200 OK`, and `podman ps` showed the container running the image `ghcr.io/gitt-oss-oss/pyforum:latest`.

### 3.3. Self-hosted runner

The virtual machines are reachable only from the Mac, so GitHub’s own runners cannot connect to them. A self-hosted runner was installed on `ol-app`. It connects to GitHub on its own and picks up the jobs that are labelled for it.

1. Downloaded the runner (version 2.338.2, `linux-arm64`) and unpacked it into `~/actions-runner`.
2. Installed its dependencies with `sudo ./bin/installdependencies.sh`.
3. Registered it with `./config.sh ... --unattended --name ol-app --labels ol-app`. The registration token is a short-lived secret and was not stored anywhere.
4. Installed it as a system service with `sudo ./svc.sh install` and `sudo ./svc.sh start`.

The jobs are directed to this runner with `runs-on: [self-hosted, ol-app]`.

![Self-hosted runner ol-app registered for the repository](images/r5-runner-idle.png)

![Runner service connected to GitHub and running the deploy job](images/r5-runner-service.png)

### 3.4. Deploy job

The `deploy` job pulls the new image, applies the database migrations, restarts the application and then checks up to ten times that `http://127.0.0.1` answers.

### 3.5. Running the container under systemd

In the first version of the `deploy` job the job itself started the container with `podman run`. All three jobs finished green, and `podman ps` showed the container running the correct image, but the site returned `502 Bad Gateway`: the application did not answer on port 8000 of the VM, although the gunicorn log inside the container was clean. Recreating the container by hand from a normal login session restored the site immediately.

The cause was not confirmed. The working explanation is that a container started from inside the runner’s service loses its published port when the job ends. For this reason the container is now described as a Podman Quadlet unit, so systemd owns it:

```
[Container]
ContainerName=pyforum
Image=ghcr.io/gitt-oss-oss/pyforum:latest
EnvironmentFile=%h/pyforum/.env
PublishPort=127.0.0.1:8000:8000

[Service]
Restart=always

[Install]
WantedBy=default.target
```

The file is `~/.config/containers/systemd/pyforum.container`, and `loginctl enable-linger` lets the user’s services run without an open session. The `deploy` job now restarts the service with `systemctl --user restart pyforum`. As a side effect, the container also starts automatically after a reboot of the VM.

### 3.6. Bringing the Ansible playbook in line

The first version of `app.yml` started the container with its own module, while the `deploy` job restarted a systemd service. Using both would have conflicted over the container name `pyforum`. The playbook was therefore changed to create the same Quadlet unit: it enables lingering for the user, writes `~/.config/containers/systemd/pyforum.container`, reloads systemd and starts the service.

Two runs were used to check it. The first ran against the VM where the unit already existed (`ok=15, changed=0`). For the second, the unit file was deleted and the service stopped by hand, and the playbook recreated both (`ok=16, changed=3`).

That run exposed a small ordering problem. A `curl` made immediately after the playbook returned `502 Bad Gateway`, and the site answered `200 OK` a few seconds later. The restart of the service is an Ansible handler, and handlers run at the end of the play, after the playbook’s own check that the site answers, so the check tested the old service. A `flush_handlers` step was added before the check. A repeated run from a deleted unit (`ok=16, changed=3`) returned `200 OK` immediately.

![PLAY RECAP of a run against the VM where the unit already existed (ok=15, changed=0)](images/r4-play-recap.png)

## 4. Verification

After the change, the pipeline was run again with a push to `main`.

- The jobs `test`, `docker` and `deploy` ran for this push; the result of each job is shown on the Actions page.
- Several minutes after the job had finished, `curl -I http://192.168.64.30` still returned `200 OK` with `Server: nginx` and the application’s headers.
- `systemctl --user status pyforum` showed `active (running)` with a start time that was later than the manual start, which matches the restart made by the `deploy` job.

![Jobs test, docker and deploy](images/r5-actions-jobs.png)

![Application service under systemd](images/r5-app-service.png)

![curl for ports 80 and 8000](images/r5-curl.png)

## 5. Problems and Solutions

| # | Problem | Cause | Solution |
| --- | --- | --- | --- |
| 1 | An image built on GitHub would not run on the VMs | The VMs are ARM (`aarch64`), GitHub’s runners are x86 | Build for `linux/amd64` and `linux/arm64` with QEMU |
| 2 | The runner service fails with `status=203/EXEC` and `Permission denied` | SELinux is in Enforcing mode, and the runner files in the home folder carry the label `user_home_t`, which a system service may not execute | `semanage fcontext -a -t bin_t "$HOME/actions-runner(/.*)?"` followed by `restorecon -R ~/actions-runner`; SELinux stays enabled (the semanage tool comes from the package policycoreutils-python-utils, which had to be installed first) |
| 3 | Green deploy, but the site returns `502 Bad Gateway` | The container started by the runner job lost its published port after the job ended (not confirmed) | Run the container as a systemd service (Quadlet) and let the job only restart it |
| 4 | The runner was started in the wrong place at first | The commands were entered on the Mac instead of inside the VM | Repeated them inside `ol-app` after `limactl shell ol-app` |

## 6. Result

- The image is built once in CI, stored in ghcr.io with two tags and pulled by the server.
- Every push to `main` that passes the tests is deployed automatically, with no manual steps on the server.
- The application container is managed by systemd and starts after a VM reboot.
- The tasks of the cards Artifact Management, Deploying a Containerized Web Application and Implement CI/CD are covered by this work.

## 7. Limitations and Next Steps

- The runner was installed and registered by hand. This can also be automated.
- The runner has access to the application server. For this reason the `deploy` job is limited to pushes to `main` and is never run for pull requests from forks.
- The deploy always uses the `latest` tag. Using the commit-hash tag would make rollbacks easier.
- The database migrations run before the restart, so a migration that is incompatible with the old code could cause a short outage.
- The passwords in `.env` are test values.
- The runner service stopped by itself after a connection loss and had to be started again with `systemctl start`; during that time the `deploy` jobs waited in the queue and ran as soon as the runner returned.
- The `deploy` job runs on every push to `main`, including pushes that change only the reports; a path filter in the workflow would avoid this.

## 8. Conclusions

The deployment now runs end to end from a git push to a running container. Most of the problems came from the platform rather than from the pipeline: a different CPU architecture, SELinux rules on Oracle Linux, and the way a container behaves when it is started from inside a service. Each was found, explained and fixed, and the SELinux and architecture issues are worth keeping in the documentation for anyone who repeats this setup.
