# Report 4. Automating the pyforum Deployment with Ansible

**Author:** Viacheslav Rudenko\
**Project:** pyforum (Django + PostgreSQL)\
**Repository:** https://github.com/Gitt-oss-oss/pyforum (folder `ansible/`)

## 1. Objective

Replace the manual setup of the two Oracle Linux virtual machines (see Report 3) with Ansible playbooks, so that the whole scheme can be rebuilt from empty machines with one command.

## 2. Environment

| Parameter | Value |
| --- | --- |
| Control machine | Mac with Apple Silicon |
| Ansible | ansible-core 2.22.1 (installed with Homebrew) |
| Collections | `ansible.posix` 2.2.2, `containers.podman` 1.21.2 |
| Managed hosts | `ol-db` (192.168.104.1) and `ol-app` (192.168.104.3), Oracle Linux 9 on Lima |
| Connection | SSH, using the configuration files that Lima generates for each VM |

## 3. Structure of the `ansible/` Folder

| File | Purpose |
| --- | --- |
| `inventory.ini` | Two groups, `db` and `app`, each pointing to the Lima SSH configuration of its VM |
| `db.yml` | Configures the database server |
| `app.yml` | Configures the application server |
| `site.yml` | Runs `db.yml` and then `app.yml` |

Because the inventory reuses the SSH configuration of Lima, no separate keys or passwords were needed. The connection was checked with `ansible -i inventory.ini all -m ping`; both hosts answered `pong`.

![ansible ping of both VMs](images/r4-ansible-ping.png)

## 4. What the Playbooks Do

*The description of `app.yml` below is the first version of the playbook. The current version, which pulls the image from a registry and creates a systemd unit, is described in section 5.3.*

**`db.yml`** (host group `db`):

1. Installs the PostgreSQL 16 server from the module stream.
2. Initializes the database cluster (only if it does not exist yet).
3. Enables network listening and adds the `pg_hba.conf` rule that lets only the application server reach the `forum` database.
4. Starts and enables PostgreSQL.
5. Creates the database user and the database (only if they do not exist).
6. Opens port 5432 in `firewalld` for the application server’s address only.

**`app.yml`** (host group `app`):

1. Installs Podman, Git and Nginx.
2. Clones or updates the repository.
3. Creates the `.env` file with permissions `0600`.
4. Builds the image with Podman and applies the migrations.
5. Runs the application container with the port published only on `127.0.0.1:8000`.
6. Allows Nginx to connect to the application port in SELinux (`httpd_can_network_connect`).
7. Writes the Nginx proxy configuration and starts Nginx.
8. Opens the HTTP service in `firewalld`.
9. Checks that the application answers with `200 OK` through Nginx, retrying up to ten times.

## 5. Verification

### 5.1. Idempotence on machines configured by hand

The playbooks were first run against the VMs that had been configured manually in Report 3.

| Run | ol-db | ol-app |
| --- | --- | --- |
| `db.yml` | ok=9, changed=0 | not run |
| `app.yml`, first run | not run | ok=12, changed=3 |
| `app.yml`, second run | not run | ok=12, changed=0 |
| `site.yml` | ok=9, changed=0 | ok=12, changed=0 |

The three changes in the first `app.yml` run were small differences from the manual setup (the tasks that reported changes were not inspected in detail; the cause may be, for example, the file permissions of `.env`). A repeated run changed nothing, so the playbooks are idempotent and describe the real state of the servers. The numbers in this table belong to the first version of `app.yml`; the current version has more tasks (see section 5.3).

### 5.2. Rebuilding from scratch

Both VMs were deleted and created again:

```
limactl delete -f ol-app ol-db
limactl start --name=ol-db --tty=false --network=vzNAT --network=lima:user-v2 --cpus=1 --memory=1 --disk=20 template:oraclelinux-9
limactl start --name=ol-app --tty=false --network=vzNAT --network=lima:user-v2 --cpus=1 --memory=1 --disk=20 template:oraclelinux-9
```

This time the `user-v2` network was requested when the VMs were created, so no separate step was needed to connect them. The new machines received the same addresses as before (`192.168.104.1` and `192.168.104.3`), and then one command configured everything:

```
ansible-playbook -i inventory.ini site.yml
```

| Host | ok | changed | failed |
| --- | --- | --- | --- |
| ol-db | 10 | 9 | 0 |
| ol-app | 13 | 11 | 0 |

After the run, `curl -I http://192.168.64.30` returned `200 OK` with the application’s headers and `Server: nginx`, while a request to port 8000 could not connect. The result is the same as in the manual setup, with no manual steps.



### 5.3. Changes after Report 5

Once the application image was published to a registry (see Report 5), the `app.yml` playbook was changed:

- It no longer installs Git, clones the repository or builds the image. The image is pulled from `ghcr.io/gitt-oss-oss/pyforum:latest`.
- The container is described as a Podman Quadlet unit and runs as a systemd service of the user, so it starts again after a reboot of the VM.
- A `flush_handlers` step runs the pending restart before the final check, because a check made before the restart tested the old service.

A run against the VM where the unit already existed finished with `ok=15, changed=0`. After the unit file was deleted and the service stopped, the playbook recreated them (`ok=16, changed=3`) and the site answered `200 OK` right away. These changes replace the git clone and image build steps listed in section 4, and they remove two of the limitations below (building the image on the server, and the container not being managed by systemd).

The automatic start was confirmed when the VMs were stopped and started again: the forum answered without any manual step.

![PLAY RECAP of a repeated run](images/r4-play-recap.png)

![curl for ports 80 and 8000](images/r4-curl.png)

## 6. Limitations and Next Steps

- The IP addresses of the VMs are written into the playbooks. They are assigned by DHCP and happened to repeat after the VMs were recreated, but this is not guaranteed.
- The passwords are test values written in plain text in the playbooks. For a real deployment they should be moved to Ansible Vault.
- The paths in `inventory.ini` are specific to one user’s home folder and have to be adjusted on another computer.
- The playbooks target Oracle Linux; the Ubuntu stand from Report 2 is not covered.
- The total run time was not measured.

## 7. Conclusions

The manual setup from Report 3 is now described in code. The same four files rebuild the database server and the application server from empty machines, and a repeated run changes nothing. This makes the deployment reproducible and reviewable in Git. Building the image in CI, publishing it to a registry and deploying it automatically were added afterwards and are described in Report 5.
