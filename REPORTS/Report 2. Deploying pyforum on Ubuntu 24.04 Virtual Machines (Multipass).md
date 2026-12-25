# Report 2. Deploying pyforum on Ubuntu 24.04 Virtual Machines (Multipass)

**Author:** Viacheslav Rudenko\
**Project:** pyforum (Django + PostgreSQL)\
**Repository:** https://github.com/Gitt-oss-oss/pyforum

## 1. Objective

Deploy pyforum in a three-tier layout on two Ubuntu 24.04 virtual machines: one VM for the web server and the application, one VM for the database. Confirm that the database is reachable only from the application VM and that only Nginx is exposed.

## 2. Architecture

```
Browser → Nginx (port 80) → gunicorn + Django in Docker (127.0.0.1:8000) → PostgreSQL (VM db, port 5432)
```

- **VM app** (192.168.252.3): Nginx as a reverse proxy and a Docker container with the application.
- **VM db** (192.168.252.2): PostgreSQL 16. It accepts connections only from the app VM.
- Port 8000 of the application is bound to `127.0.0.1`, so it cannot be reached directly from outside.

## 3. Environment

| Parameter | Value |
| --- | --- |
| Hypervisor | Multipass |
| OS | Ubuntu 24.04 LTS |
| VM resources | 1 CPU, 1 GB RAM, 8 GB disk each |
| Container engine | Docker |
| Nginx | 1.24.0 |
| PostgreSQL | 16 |
| VM network | 192.168.252.0/24 |

## 4. Procedure

### 4.1. Creating the virtual machines

Two machines were created with Multipass, one for the database and one for the application:

```
multipass launch 24.04 --name db --cpus 1 --memory 1G --disk 8G
multipass launch 24.04 --name app --cpus 1 --memory 1G --disk 8G
```

![multipass list with both VMs running](images/r2-multipass-list.png)

### 4.2. VM db

1. Installed PostgreSQL 16 and created the user `forum_user` and the database `forum`.
2. Enabled network listening in `postgresql.conf` (`listen_addresses = '*'`).
3. Added a rule to `pg_hba.conf` that lets only the app VM reach the `forum` database: `host forum forum_user 192.168.252.3/32 scram-sha-256`
4. Restarted PostgreSQL and confirmed that it listens on port 5432.

### 4.3. VM app

1. Installed the PostgreSQL client and checked the connection to the database VM: `psql -h 192.168.252.2 -U forum_user -d forum -c "SELECT 1;"`. The query returned `1`.
2. Installed Docker and built the application image from the repository.
3. Created `.env` with `DB_HOST=192.168.252.2` and applied the migrations from a container on the app VM against the database on the db VM.
4. Started the container with the port published only on `127.0.0.1:8000`.
5. Installed Nginx, removed the default site and configured a proxy to `127.0.0.1:8000`.
6. Verified from outside: port 80 returns `200 OK` with the application’s headers, and port 8000 is unreachable.

![Forum in the browser at 192.168.252.3](images/r2-forum-browser.png)

![curl for ports 80 and 8000](images/r2-curl.png)

## 5. Problems and Solutions

| Problem | Cause | Solution |
| --- | --- | --- |
| `502 Bad Gateway` after the port was moved to `127.0.0.1` | The container had not been recreated, so Nginx had nothing to proxy to | Recreated the container with the binding to `127.0.0.1` |

## 6. Result

- The application works through Nginx, with the database on a separate VM.
- The database accepts connections only from the application VM (`pg_hba.conf`).
- Port 8000 is closed to outside connections; only port 80 is exposed.
- The container is configured to restart automatically with the VM (`--restart unless-stopped`). When the VMs were started again with `multipass start --all`, the forum answered without any manual step.

## 7. Limitations

- Everything on this stand was configured by hand. Ansible automation was done later for the Oracle Linux stand (see Report 4).
- The passwords are test values and must be replaced for a real deployment.
- There is no HTTPS, monitoring or centralized logging yet.
