# Report 6. Load Balancing for the pyforum Web Application

**Author:** Viacheslav Rudenko\
**Project:** pyforum (Django + PostgreSQL)\
**Repository:** https://github.com/Gitt-oss-oss/pyforum

## 1. Objective

Run two application servers behind a load balancer, so that requests are shared between them and the site stays available when one of the application servers is stopped.

## 2. Architecture

```
Browser → ol-lb (Nginx) ─┬→ ol-app  (Podman: gunicorn + Django) ─┐
                         └→ ol-app2 (Podman: gunicorn + Django) ─┴→ ol-db (PostgreSQL)
```

- **ol-lb:** a new VM with Nginx as the load balancer. It becomes the entry point of the site.
- **ol-app2:** a second application server that runs the same image from ghcr.io as ol-app.
- **ol-db:** unchanged, except that it also accepts connections from ol-app2.

## 3. Procedure

### 3.1. Creating the second application VM

The second application server was created with the same parameters as the first one, with both networks (`vzNAT` to reach it from the Mac, `user-v2` to reach the database):

```
limactl start --name=ol-app2 --tty=false --network=vzNAT --network=lima:user-v2 --cpus=1 --memory=1 --disk=20 template:oraclelinux-9
```

The load balancer `ol-lb` was created with the same command and the name `ol-lb`. The four VMs received these addresses:

| VM | Role | Address between VMs | Address from the Mac |
| --- | --- | --- | --- |
| ol-db | database | 192.168.104.1 | 192.168.64.29 |
| ol-app | application server | 192.168.104.3 | 192.168.64.30 |
| ol-app2 | second application server | 192.168.104.4 | 192.168.64.31 |
| ol-lb | load balancer | 192.168.104.5 | 192.168.64.32 |

![limactl list with all four VMs running](images/r6-limactl-list.png)

### 3.2. Letting the database accept the second server

The `db.yml` playbook was changed to take a list of application addresses (`192.168.104.3` and `192.168.104.4`) instead of one. For every address it adds a rule to `pg_hba.conf` and a rich rule to `firewalld`. The inventory got a second host in the `app` group. Ansible reached all three machines with a `ping`, and the run of `db.yml` finished with `ok=10, changed=3, failed=0`.

![ansible ping of the three machines](images/r6-ansible-ping.png)

![PLAY RECAP of db.yml](images/r6-db-playbook.png)

### 3.3. Configuring the second application server

The playbook `app.yml` works for the whole `app` group, so it needed no changes to set up the new server. It was run only for the new host:

```
ansible-playbook -i inventory.ini app.yml --limit ol-app2
```

The result was `ok=17, changed=13, failed=0`, and `curl -I http://192.168.64.31` returned `200 OK`.

![PLAY RECAP and curl for ol-app2](images/r6-app2-playbook.png)

### 3.4. Configuring the load balancer

A new host group `lb` was added to the inventory, and a new playbook `lb.yml` configures Nginx on `ol-lb`. The playbook `site.yml` now runs `db.yml`, `app.yml` and `lb.yml` in this order. The playbook:

- installs Nginx and allows it to connect to other servers in SELinux (`httpd_can_network_connect`);
- writes an `upstream` block with the two application servers and a `proxy_pass` to it, so requests are shared between them in turn (the default round-robin method);
- opens the HTTP service in `firewalld`;
- applies pending reloads and checks that the site answers `200 OK`.

The balancer sends requests to port 80 of the application servers. Their port 8000 cannot be used for this, because it is bound to `127.0.0.1` inside each server.

To see which server answers, the Nginx configuration of the application servers in `app.yml` got the header `X-Served-By: $hostname`. The full run of `site.yml` finished as follows:

| Host | ok | changed | failed |
| --- | --- | --- | --- |
| ol-db | 9 | 0 | 0 |
| ol-app | 16 | 2 | 0 |
| ol-app2 | 16 | 2 | 0 |
| ol-lb | 8 | 6 | 0 |

`curl -I http://192.168.64.32` returned `200 OK` with the header `X-Served-By: lima-ol-app2`, so the request had passed through the balancer to one of the servers.

![PLAY RECAP of site.yml with four machines](images/r6-play-recap.png)

## 4. Verification

### 4.1. Distribution of requests

Ten requests were sent to the balancer, and the answers were counted by the `X-Served-By` header:

```
for i in $(seq 1 10); do curl -sI http://192.168.64.32 | grep -i x-served-by; done | sort | uniq -c
```

The result was 5 answers from `lima-ol-app` and 5 from `lima-ol-app2`.

![Requests shared between the two servers](images/r6-balancing.png)

### 4.2. One server stopped

The second application server was stopped with `limactl stop ol-app2`, and ten requests were sent again. Nine of them returned `200 OK` from `lima-ol-app`, but only nine answers came back, so one request was lost.

![Ten requests with ol-app2 stopped](images/r6-failover-before.png)

The working explanation is that Nginx first tried the unavailable server and waited for the connection longer than the 10 seconds allowed to `curl`. This was not proven directly. To test it, `proxy_connect_timeout 2s` was added to the balancer configuration and `lb.yml` was run again. With `ol-app2` still stopped, all ten requests returned `200 OK` from `lima-ol-app`, which is consistent with the explanation.

![Ten requests after the shorter connect timeout](images/r6-failover-after.png)

### 4.3. Server returned

After `limactl start ol-app2` the first check of ten requests gave 6 answers from `lima-ol-app` and 4 from `lima-ol-app2`. The reason was not investigated. A repeated check a little later gave 5 and 5 again.

![Distribution after ol-app2 returned](images/r6-balancing-restored.png)

The forum is available in the browser at the address of the balancer.

![The forum at the address of the load balancer](images/r6-forum-browser.png)

## 5. Problems and Solutions

| Problem | Cause | Solution |
| --- | --- | --- |
| One of ten requests got no answer while `ol-app2` was stopped | Probably a connection attempt to the stopped server that took longer than the `curl` limit | Added `proxy_connect_timeout 2s` to the balancer; the next check returned ten of ten answers |
| Lima prints `failed to listen tcp: 0.0.0.0:80 ... address already in use` when a VM starts | Lima tries to forward ports 80 and 8000 of each VM to the Mac, and another VM already holds them | No action needed; it does not affect the balancer, which talks to the servers over the VM network |

## 6. Result

- Two application servers run the same image behind one Nginx load balancer.
- Requests are shared between the servers in turn (5 and 5 out of ten).
- When one application server is stopped, the site keeps answering from the other one.
- The whole scheme of four VMs, including the balancer, is configured by one command: `ansible-playbook -i inventory.ini site.yml`.

## 7. Limitations and Next Steps

- The automatic deployment from Report 5 runs only on `ol-app`, where the runner is installed. A new image reaches `ol-app2` only when `app.yml` is run for it, so the two servers can run different versions.
- The addresses of the application servers are written into `lb.yml` and `db.yml`. They come from DHCP, so if a VM gets a different address, the balancer and the database rule must be updated.
- The load balancer is a single point of failure.
- The application servers are still reachable directly on port 80 from the Mac, so the balancer is not the only entry point.
- The passwords are test values.
- There is no HTTPS, monitoring or centralized logging yet.

## 8. Conclusions

Adding a second application server and a load balancer needed only small changes to the existing playbooks, because the group `app` and the playbooks were already written for several servers. The check with a stopped server showed that the default behaviour was not enough: a lost request revealed that the connection timeout of the balancer should be short. After that the site stayed available with one of the two servers down. The next stages are monitoring and logging, and updating both application servers automatically.
