# deploy (Phase 3)

Four things live here:

| Folder | What | Checked how |
|---|---|---|
| `monitoring/` | Prometheus config, alert rules, a Grafana dashboard | Loaded by the Compose stack below |
| `loadtest/` | A k6 load test for the upload service | Run against a local stack |
| `terraform/` | One AWS server with k3s on it | Not checked in CI - **never applied** |
| `k8s/` | The app on k3s, HTTPS only | Schema check in CI (kubeconform) only - **never applied to a cluster** |

The Terraform and k3s files have not been run against a real AWS account or
cluster. Read them before you use them, and expect to fix things the first time.

## 1. The queue path and monitoring on your own computer

Needs Docker Desktop running, and three secrets in `.env` (the scale stack
has no default passwords, so it will not start without them). Make each one
with `python -c "import secrets; print(secrets.token_urlsafe(24))"`:

```
REDIS_PASSWORD=...
PCDOCTOR_METRICS_TOKEN=...
GRAFANA_PASSWORD=...
```

```bash
docker compose -f docker-compose.yml -f docker-compose.scale.yml up -d --build
```

- Dashboard: http://localhost:8080 (as before)
- Upload service: http://localhost:8090
- Prometheus: http://localhost:9090 (Status > Target health should show three "UP")
- Grafana: http://localhost:3000 - sign in as `admin` with your `GRAFANA_PASSWORD`, open the "PC Doctor" dashboard

Send a run through the queue and open its private link:

```bash
curl -F file=@PCDoctor-run.zip -F label="bench 1" http://localhost:8090/upload
```

The reply has a `status_url` (ask it until it says `done`) and a `share_key`:
open `http://localhost:8080/r/<share_key>`.

Stop it with:

```bash
docker compose -f docker-compose.yml -f docker-compose.scale.yml down
```

## 2. Load test

Install [k6](https://grafana.com/docs/k6/latest/set-up/install-k6/). Start the
stack with the hourly upload limit lifted (for the test only):

```bash
PCDOCTOR_UPLOADS_PER_HOUR=1000000 PCDOCTOR_UPLOAD_IN_FLIGHT=40 docker compose -f docker-compose.yml -f docker-compose.scale.yml up -d
```

(`PCDOCTOR_UPLOAD_IN_FLIGHT`, 8 by default, is how many uploads the service
receives at once; more get a 503. Keep it at least the number of VUs.)

```bash
python deploy/loadtest/make_run.py
```

```bash
k6 run -e VUS=20 -e DURATION=2m deploy/loadtest/upload.js
```

Record requests per second, the 95th percentile, the error rate and the load
(VUs, duration, which machine) in `docs/results.md`. Test only your own
machines.

## 3. The cloud: one AWS server, k3s, HTTPS

**Rule: the app is never reachable from the internet without HTTPS.** The
ingress here redirects HTTP and gets a Let's Encrypt certificate, which needs
a domain name pointed at the server. Do not open the server's port 8080 or use
its bare IP address instead.

You need: an AWS account, a domain name, [Terraform](https://developer.hashicorp.com/terraform/install),
and an SSH key.

### Make the server

```bash
cd deploy/terraform
cp terraform.tfvars.example terraform.tfvars   # then fill it in, incl. k3s_version
terraform init
terraform plan      # read what it will create
terraform apply
```

`k3s_version` has no default: pick one release from
https://github.com/k3s-io/k3s/releases (for example `v1.NN.N+k3s1`). Terraform
refuses a channel name such as `stable`. It is used only when the server is
first built; upgrade k3s on the server itself after that.

It prints the server's address. Create an **A record** for your domain
pointing at it. `terraform destroy` removes everything (and the data on it).

### Put the app on it

On the server (`ssh ubuntu@<address>`):

```bash
git clone https://github.com/HU3YN/PC-Doctor.git && cd PC-Doctor
sudo apt-get install -y docker.io
for name in api upload web; do
  dir=$([ $name = upload ] && echo upload-service || echo $name)
  sudo docker build -t pcdoctor/$name:local -f $dir/Dockerfile .
  sudo docker save pcdoctor/$name:local | sudo k3s ctr images import -
done
```

Install cert-manager (it gets and renews the HTTPS certificate):

```bash
sudo k3s kubectl apply -f https://github.com/cert-manager/cert-manager/releases/latest/download/cert-manager.yaml
```

Create the secrets. They live only in the cluster - never in this repository:

```bash
sudo k3s kubectl create namespace pcdoctor
sudo k3s kubectl -n pcdoctor create secret generic pcdoctor-secrets \
  --from-literal=postgres-password="$(openssl rand -hex 24)" \
  --from-literal=metrics-token="$(openssl rand -hex 24)" \
  --from-literal=redis-password="$(openssl rand -hex 24)" \
  --from-literal=grafana-password="$(openssl rand -hex 12)"
```

The monitoring config comes from the files in `deploy/monitoring`:

```bash
k="sudo k3s kubectl -n pcdoctor"
$k create configmap prometheus-alerts --from-file=deploy/monitoring/alerts.yml
$k create configmap grafana-datasources --from-file=deploy/monitoring/grafana/provisioning/datasources
$k create configmap grafana-providers --from-file=deploy/monitoring/grafana/provisioning/dashboards
$k create configmap grafana-dashboards --from-file=deploy/monitoring/grafana/dashboards
```

Put your domain and email into `deploy/k8s/ingress.yaml` (two placeholders), then:

```bash
sudo k3s kubectl apply -k deploy/k8s
sudo k3s kubectl apply -f deploy/k8s/traefik-config.yaml
sudo k3s kubectl -n pcdoctor get pods     # wait for all "Running"
```

`traefik-config.yaml` gives Traefik, the ingress that comes with k3s, 5
minutes to read a request instead of its default 60 seconds, so a large run
on a slow link is not cut off at the ingress (the upload service reads a
request for up to 5 minutes). It changes k3s's own Traefik in `kube-system`, so it is
applied on its own. Check that it took:
`sudo k3s kubectl -n kube-system get deploy traefik -o yaml | grep readTimeout`.

### Create the master account straight away

Until it exists, whoever has the setup code can claim the server. Read the code
and use it at `https://<your domain>` immediately:

```bash
sudo k3s kubectl -n pcdoctor exec deploy/api -- cat /data/setup-code.txt
```

### Look at the monitoring

Prometheus and Grafana are not published. From your own computer:

```bash
ssh -L 3000:localhost:3000 ubuntu@<address> sudo k3s kubectl -n pcdoctor port-forward svc/grafana 3000:3000
```

then open http://localhost:3000.

### Before you rely on it

- Back up: **Work log > Back up (.json)** in the dashboard, and `pg_dump` from the `db` pod.
- The upload pod's `/tmp` (where uploads are spooled while they arrive) is
  limited to 2Gi, which fits `PCDOCTOR_UPLOAD_IN_FLIGHT` (8) uploads of 201 MB.
  Raise both together, or the pod is evicted when `/tmp` fills.
- PostgreSQL 16 to 19 (December 2026): the `db` pod's `upgrade-from-16`
  container copies an existing PostgreSQL 16 database (the `pgdata` folder
  on the same volume) into PostgreSQL 19 once, and the database reports
  ready only after that, so the API cannot start on an empty database.
  `kubectl -n pcdoctor logs db-0 -c upgrade-from-16` shows the row counts
  it checked. The old `pgdata` folder stays on the volume as a backup.
  Tried with Docker standing in for the pod (same images, volume layout
  and command), not on a real cluster.
- The Grafana password is in the secret:
  `kubectl -n pcdoctor get secret pcdoctor-secrets -o jsonpath='{.data.grafana-password}' | base64 -d`
- Check current AWS pricing and free-tier terms; a `t3.small` with an Elastic IP is not free.
