# Report 7. Monitoring with Prometheus and Grafana

**Author:** Viacheslav Rudenko\
**Project:** pyforum (Django + PostgreSQL)\
**Repository:** https://github.com/Gitt-oss-oss/pyforum (folder `ansible/`)

## 1. Objective

Collect metrics of all virtual machines of the deployment (processor, memory, disk, network) in one place and show them on a dashboard, so that the state of the servers can be seen without logging in to each of them.

## 2. Architecture

```
ol-db, ol-app, ol-app2, ol-lb, ol-mon  (node_exporter, port 9100)
            ↑ metrics every 15 seconds
        Prometheus (ol-mon, port 9090) ← Grafana (ol-mon, port 3000) ← browser on the Mac
```

- **node\_exporter** runs on every VM and publishes the metrics of that machine on port 9100.
- **Prometheus** on the new VM `ol-mon` collects the metrics of all five machines and stores them.
- **Grafana** on `ol-mon` reads the data from Prometheus and draws the dashboards.

## 3. Environment

| Parameter | Value |
| --- | --- |
| New VM | `ol-mon`, Oracle Linux 9, 2 CPUs, 2 GB RAM, 20 GB disk |
| Address of ol-mon | 192.168.104.6 between the VMs, 192.168.64.33 from the Mac |
| node\_exporter | 1.13.1, installed from the official release archive (`linux-arm64`) |
| Prometheus | image `prom/prometheus:v3.16.0` |
| Grafana | image `grafana/grafana:latest` |
| Container engine | Podman, containers managed by systemd (Quadlet) |

The monitored machines are `ol-db`, `ol-app`, `ol-app2`, `ol-lb` and `ol-mon` itself.

## 4. Procedure

### 4.1. Creating the monitoring VM

The VM was created with the same two networks as the other VMs, but with more resources, because Prometheus and Grafana need more memory than the application servers:

```
limactl start --name=ol-mon --tty=false --network=vzNAT --network=lima:user-v2 --cpus=2 --memory=2 --disk=20 template:oraclelinux-9
```

![limactl list with all five VMs running](images/r7-limactl-list.png)

### 4.2. node\_exporter on every VM

A new host group `mon` was added to the Ansible inventory, and a new playbook `node_exporter.yml` was written for the group `all`. For each machine the playbook:

1. creates a system user `node_exporter` without a login shell;
2. downloads and unpacks the release archive and installs the binary into `/usr/local/bin`;
3. describes the program as a systemd service, starts it and enables it at boot;
4. adds a `firewalld` rule that opens port 9100 only for the address of the monitoring server, `192.168.104.6`.

The run finished with `ok=8, changed=7, failed=0` on each of the five machines.

![PLAY RECAP of node_exporter.yml](images/r7-node-exporter.png)

Two checks confirmed that the firewall rule works as intended. From `ol-mon`, a request to `http://192.168.104.3:9100/metrics` returned metrics. From the Mac, a request to port 9100 of each of the five VMs returned the code `000` (no connection) every time.

![Port 9100 from the Mac, code 000 for all five VMs](images/r7-port-9100-closed.png)

One detail can be confusing: the command `lsof -nP -iTCP:9100` on the Mac shows the program `limactl` listening on `127.0.0.1:9100`. This is the port forwarding that Lima creates from the VMs to the Mac itself. It is not the address of any VM and does not make the exporters reachable from the network.

### 4.3. Prometheus and Grafana

A playbook `monitoring.yml` configures the host group `mon`. It was added to `site.yml` after `node_exporter.yml`. The playbook:

- installs Podman and writes the configuration files `/etc/prometheus/prometheus.yml` and a Grafana data source file;
- describes both programs as Podman Quadlet units, so systemd starts them and restarts them if they stop;
- configures Prometheus to collect metrics from port 9100 of the five VMs every 15 seconds, with a label `host` for each machine;
- connects Grafana to Prometheus automatically as its default data source;
- opens ports 3000 and 9090 in `firewalld` only for the network of the Mac, `192.168.64.0/24`;
- waits until `http://127.0.0.1:9090/-/ready` and `http://127.0.0.1:3000/api/health` answer `200 OK`.

The run finished with `ok=13, changed=10, failed=0`. A query to the Prometheus API (`query=up`) returned 5 targets, all of them up.

![PLAY RECAP of monitoring.yml and 5 targets, 5 up](images/r7-monitoring-playbook.png)

The page `http://192.168.64.33:9090/targets` shows the same: all five machines are in the state UP.

![Targets page in Prometheus](images/r7-prometheus-targets.png)

### 4.4. Dashboard

Grafana is available at `http://192.168.64.33:3000`. A ready dashboard, Node Exporter Full (number 1860 on grafana.com), was imported with the Prometheus data source. The field Host at the top of the dashboard selects the machine, and it shows the load of the processor, memory, disk and network of that machine.

![Grafana dashboard for the host ol-app](images/r7-grafana-dashboard.png)

## 5. Result

- Metrics of all five VMs are collected by one Prometheus server every 15 seconds.
- The dashboard shows the state of any machine from the list.
- The ports of node\_exporter are closed for everyone except the monitoring server. The ports of Prometheus and Grafana are open only for the network of the Mac.
- The whole monitoring system is configured by Ansible and is a part of the scheme: `ansible-playbook -i inventory.ini site.yml` configures all six playbooks.

## 6. Limitations and Next Steps

- The Grafana administrator password is a test value written in the playbook; it should be moved to Ansible Vault.
- The Grafana image uses the tag `latest`, so its version is not fixed.
- The monitoring uses only the metrics of the machines. Metrics of Nginx, of the application and of PostgreSQL are not collected yet.
- No alerts are configured: a stopped server is visible on the dashboard, but nobody is notified.
- The addresses of the machines are written into the playbooks and come from DHCP.
- The web interfaces of Prometheus and Grafana use plain HTTP.
- The data of Prometheus and Grafana are kept in volumes on `ol-mon`, which is a single machine without a copy.

## 7. Conclusions

Monitoring fits the scheme built in the previous reports without changes to the application: the new machine and the new playbooks were added to the same Ansible project, and the existing firewall approach (open a port for one address only) was reused. The dashboard now gives the data needed for the next card, which is to watch the use of resources and to plan the scaling of the application.
