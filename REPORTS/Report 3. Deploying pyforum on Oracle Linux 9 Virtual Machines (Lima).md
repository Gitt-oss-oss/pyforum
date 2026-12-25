# Report 3. Deploying pyforum on Oracle Linux 9 Virtual Machines (Lima)

**Author:** Viacheslav Rudenko\
**Project:** pyforum (Django + PostgreSQL)\
**Repository:** https://github.com/Gitt-oss-oss/pyforum

## 1. Objective

Repeat the two-VM deployment on Oracle Linux 9 and record what differs from Ubuntu. The task card requires Oracle Linux VMs, and the Mac used for the work has Apple Silicon, where Multipass only offers Ubuntu. For this reason Lima was used.

## 2. Architecture

```
Browser → Nginx (port 80) → gunicorn + Django in Podman (127.0.0.1:8000) → PostgreSQL (VM ol-db, port 5432)
```

## 3. Environment

| Parameter | Value |
| --- | --- |
| Hypervisor | Lima 2.3.1 (vz driver) |
| OS | Oracle Linux Server 9.8 |
| VM resources | 1 CPU, 1 GB RAM, 20 GB disk each |
| Container engine | Podman 5.8.2 |
| Nginx | 1.20.1 |
| PostgreSQL | 16 (module stream `postgresql:16`) |
| Network between VMs | `user-v2`, 192.168.104.0/24 |
| Network to the Mac | `vzNAT`, 192.168.64.0/24 |

| VM | Address between VMs | Address from the Mac |
| --- | --- | --- |
| ol-db | 192.168.104.1 | 192.168.64.29 |
| ol-app | 192.168.104.3 | 192.168.64.30 |

## 4. Procedure

### 4.1. Creating the virtual machines

Each VM was created from the `oraclelinux-9` template:

```
limactl start --name=ol-db --tty=false --network=vzNAT --cpus=1 --memory=1 --disk=20 template:oraclelinux-9
```

The same command with `--name=ol-app` created the second VM. After the start, `cat /etc/oracle-release` confirmed Oracle Linux Server release 9.8.

The VMs on `vzNAT` could be reached from the Mac but not from each other, so the `user-v2` network was added to both. After that a `ping` between `192.168.104.1` and `192.168.104.3` succeeded.

![limactl list with both VMs running](images/r3-limactl-list.png)

![Oracle Linux release](images/r3-oracle-release.png)

![ping between the VMs](images/r3-ping.png)

### 4.2. VM ol-db

1. Enabled the `postgresql:16` module, installed `postgresql-server` and initialized the cluster with `postgresql-setup --initdb`.
2. Started and enabled the service, then created the user `forum_user` and the database `forum`.
3. Set `listen_addresses` and added a rule to `pg_hba.conf` (the files are in `/var/lib/pgsql/data/`): `host forum forum_user 192.168.104.3/32 scram-sha-256`
4. Added a `firewalld` rule that opens port 5432 only for the ol-app address: `rule family="ipv4" source address="192.168.104.3" port port="5432" protocol="tcp" accept`

### 4.3. VM ol-app

1. Installed the PostgreSQL client and checked the connection to `192.168.104.1`; the query returned `1`.
2. Installed Podman and Git, cloned the repository into the VM’s own home folder and built the image with the same Dockerfile (`podman build -t pyforum .`).
3. Created `.env` with `DB_HOST=192.168.104.1` and ran the migrations; all of them were applied.
4. Started the container with the port published only on `127.0.0.1:8000`.
5. Installed Nginx 1.20.1 and configured the proxy in `/etc/nginx/conf.d/pyforum.conf`.
6. Allowed Nginx to connect to the application port in SELinux and opened port 80 in the firewall (see section 5).
7. Verified from the Mac: port 80 returns the application and port 8000 is unreachable.

![Forum at 192.168.64.30](images/r3-forum-browser.png)

![curl for ports 80 and 8000](images/r3-curl.png)

## 5. Differences From Ubuntu

| Area | Ubuntu 24.04 | Oracle Linux 9 |
| --- | --- | --- |
| Package manager | `apt` | `dnf` |
| Container engine | Docker | Podman (same Dockerfile) |
| PostgreSQL setup | Starts automatically after install | Needs `postgresql-setup --initdb` and an enabled module stream |
| PostgreSQL config path | `/etc/postgresql/16/main/` | `/var/lib/pgsql/data/` |
| Firewall | Not configured on the VMs | `firewalld` is active and blocks ports 5432 and 80 until opened |
| Nginx site config | `sites-available` and `sites-enabled` | `/etc/nginx/conf.d/` |
| Security policy | No extra step | SELinux blocks Nginx from connecting to the application until `httpd_can_network_connect` is set |

The two extra Oracle Linux steps for Nginx were:

- `setsebool -P httpd_can_network_connect 1`
- `firewall-cmd --permanent --add-service=http` followed by `firewall-cmd --reload`

## 6. Problems and Solutions

| Problem | Cause | Solution |
| --- | --- | --- |
| Lima: `disk shrinking is not supported` | The Oracle Linux image is larger than the requested 8 GB disk | Increased the disk to 20 GB |
| VMs on `vzNAT` cannot see each other | Isolation between VMs on that network | Added the `user-v2` network |
| `Read-only file system` on `git clone` in ol-app | The Mac home folder is mounted read-only in the VM and the shell starts there | Cloned into the VM’s own home folder (`cd ~`) |
| Nginx showed its default page and a `conflicting server name` warning | The main `nginx.conf` of Oracle Linux has its own server block on port 80 | Changed `server_name`, added `listen [::]:80` and reloaded Nginx |

## 7. Result

- The application works on Oracle Linux in the layout Nginx → application → database on a separate VM.
- The database accepts connections only from ol-app (`pg_hba.conf` and `firewalld`).
- Port 8000 is closed to outside connections; only Nginx is exposed.
- The same Dockerfile builds with both Docker and Podman.

## 8. Limitations and Next Steps

- The setup on this stand was done by hand. Ansible automation was done afterwards (see Report 4).
- The passwords are test values and must be replaced and stored as secrets.
- The container does not start automatically after a VM reboot; a systemd unit is needed (added later, see Report 5).
- IP addresses are assigned by DHCP and may change.
- Django static files are served by gunicorn; they should be served by Nginx.
- There is no HTTPS, monitoring or centralized logging yet.

## 9. Conclusions

The deployment on Oracle Linux follows the same plan as on Ubuntu, but it needs three platform-specific steps: initializing PostgreSQL, opening the firewall and adjusting SELinux. The Dockerfile and the application did not need any changes, which confirms that the container image is portable between Docker and Podman.
