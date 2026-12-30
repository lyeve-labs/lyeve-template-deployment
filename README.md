# Deploy LyEve

[LyEve](https://lyeve.com) is a self-hosted headless CMS. This repository holds the files that
put it on a host: buttons where a host has them, and one script for any server.

## Pick a host

| Host | Start | Database | Keeps uploads |
|---|---|---|---|
| Render | [![Deploy to Render](https://render.com/images/deploy-to-render-button.svg)](https://render.com/deploy?repo=https://github.com/lyeve-labs/lyeve-template-deployment) | Render Postgres, created for you | Yes, on a disk |
| DigitalOcean | [![Deploy to DigitalOcean](https://www.deploytodo.com/do-btn-blue.svg)](https://cloud.digitalocean.com/apps/new?repo=https://github.com/lyeve-labs/lyeve-template-deployment/tree/main) | A development database, created for you | With an S3 bucket |
| Google Cloud Run | [![Run on Google Cloud](https://deploy.cloud.run/button.svg)](https://deploy.cloud.run/?git_repo=https://github.com/lyeve-labs/lyeve-template-deployment.git&dir=container) | Yours | With an S3 bucket |
| Azure, one VM | [![Deploy to Azure](https://aka.ms/deploytoazurebutton)](https://portal.azure.com/#create/Microsoft.Template/uri/https%3A%2F%2Fraw.githubusercontent.com%2Flyeve-labs%2Flyeve-template-deployment%2Fmain%2Fazure%2Fvm.json) | On the VM, or yours | Yes |
| AWS, one VM | [One command](#aws) | On the VM, or yours | Yes |
| Any Ubuntu server | [Paste one file](#any-server) | On the server, or yours | Yes |
| Fly.io | [Two commands](#flyio) | Yours | Yes, on a volume |
| Railway | [Five steps](#railway) | Railway, created by you | Yes, on a volume |
| Coolify, Dokploy | [Point it at a file](#coolify-and-dokploy) | Created for you | Yes |

For several replicas and failover, use [Kubernetes](https://lyeve.com/docs/deploy/kubernetes/).

## Choose what runs

`LYEVE_RUN` takes one of three values on every host:

| `LYEVE_RUN` | What the public address answers |
|---|---|
| `console` | LyEve Console, the Admin API and the Content API. The default |
| `engine` | The Admin API and the Content API, with no console |
| `content` | The Content API alone. The Admin API answers `404` |

With `content`, create the first administrator before you close the Admin API: start with
`console` or `engine`, finish the setup, then change the value. On a server, the console and the
Admin API stay open to an SSH tunnel. The Content API keeps its own sign-in,
`POST /api/v1/auth/token`, so a strong password still matters.

There are two ways to run the parts:

- **One container** ([`container/`](container)) holds the engine, LyEve Console and a proxy, and
  publishes one port. Every host in the table that is not a VM uses it. It took about 95 MB of
  memory after its start in our test.
- **Separate containers** ([`vm/`](vm)) run the engine, the console, the proxy and PostgreSQL
  side by side with Docker Compose. A server uses this.

## After it starts

1. Open the address. A new install shows the setup page.
2. Read the setup token. In one container the engine prints it to the log as `setup_token=`. On a
   server, run `sudo grep LYEVE_SETUP_TOKEN /opt/lyeve/vm/.env` and take what is between the
   quotes.
3. Enter the token with your email address and a password. That makes the first administrator.

Then keep a copy of the secret. `LYEVE_SECRET` is the value every other key is made from, and
stored secrets cannot be read without it. On a server the copy to keep is `vm/.env`.

A new `LYEVE_SECRET` signs everyone out and changes `ENCRYPTION_KEY` with it. When the old value
has leaked, set the old `ENCRYPTION_KEY` by its own name first, so stored secrets stay readable.

## Hosts in detail

### Any server

This needs Ubuntu 24.04 with 2 GB of memory, and ports 80 and 443 open.

**A new server.** Paste [`vm/user-data.sh`](vm/user-data.sh) into the field your provider calls
user data, cloud-init or startup script. The server installs LyEve on its first start, which
takes a few minutes.

**A server you have**, with Docker on it:

```bash
git clone https://github.com/lyeve-labs/lyeve-template-deployment.git /opt/lyeve
cd /opt/lyeve/vm
./setup.sh --domain cms.example.com
```

Without `--domain` the server uses a name such as `203-0-113-9.sslip.io`, which works with HTTPS
right away. It depends on a free outside service, so use your own name for anything you keep.

| You want | Run |
|---|---|
| A database elsewhere | `./setup.sh --database-url 'postgres://user:password@host:5432/lyeve?sslmode=require'` |
| The engine without the console | `./setup.sh --run engine` |
| Only the Content API in public | `./setup.sh --run content`, then `ssh -L 8080:127.0.0.1:8080 you@server` and open `http://localhost:8080` for the console |
| A license key | Add `LYEVE_LICENSE_KEY=` to `.env`, then `./setup.sh` |
| A backup of the database | `docker compose exec -T db pg_dump -U lyeve lyeve > lyeve.sql` |
| A newer release | `git pull`, then `./setup.sh` |

`setup.sh` keeps every value in `.env` that no option replaces, and leaves the file from before as
`.env.bak`. You can run it again at any time.

### AWS

Open [CloudShell](https://console.aws.amazon.com/cloudshell/home) in the region you want, and run:

```bash
curl -fsSLO https://raw.githubusercontent.com/lyeve-labs/lyeve-template-deployment/main/aws/vm.yaml
aws cloudformation deploy --template-file vm.yaml --stack-name lyeve --capabilities CAPABILITY_IAM
aws cloudformation describe-stacks --stack-name lyeve --query 'Stacks[0].Outputs'
```

The last command prints the address, and the command that reads the setup token. To set a value,
add `--parameter-overrides Domain=cms.example.com Run=content`. The account needs a default VPC.

With `Run=content`, the `PrivateConsole` output holds the command that opens the console on your own
computer.

Change settings later with `setup.sh` on the server, and grow the disk on its EBS volume. A stack
update with another `DiskSize`, or one that finds a newer Ubuntu image, starts an empty server in
place of yours. The old server and its disk are kept when that happens.

### Azure

The button asks for a resource group and an SSH public key. The SSH port stays closed. The
deployment's outputs hold the address and the command that reads the setup token.

With `run` set to `content`, the console needs an SSH tunnel. Open the port to your own address
first:

```bash
az network nsg rule create --resource-group <group> --nsg-name lyeve --name ssh --priority 110 \
  --destination-port-ranges 22 --access Allow --protocol Tcp --source-address-prefixes <your address>
```

### Google Cloud Run

Create a database first, such as Cloud SQL or a free one at Neon, and paste its address when the
button asks for `DATABASE_URL`. A Cloud Run instance has no disk, so set an S3 bucket before you
upload files.

### DigitalOcean

The button asks for `LYEVE_SECRET`. Paste what `openssl rand -hex 32` prints. The development
database is for a trial. Attach a managed database before you rely on it.

### Fly.io

```bash
git clone https://github.com/lyeve-labs/lyeve-template-deployment.git && cd lyeve-template-deployment/container
fly launch --copy-config --secret LYEVE_SECRET="$(openssl rand -hex 32)" --secret DATABASE_URL='postgres://user:password@host:5432/lyeve?sslmode=require'
```

### Railway

1. In a project, add a service from this repository and set its root directory to `container`.
2. Add a second service from this repository with the root directory `database`. Give it a
   `POSTGRES_PASSWORD`, and a volume at `/var/lib/postgresql/data`. Railway's own Postgres signs in
   as `postgres`, which the engine refuses. This one gives the engine a user of its own.
3. On the first service, set `LYEVE_SECRET` to 32 or more random characters, `PORT` to `8080`,
   `CLIENT_IP_HEADER` to `X-Real-IP`, and `DATABASE_URL` to
   `postgres://lyeve:<password>@<database service>.railway.internal:5432/lyeve?sslmode=disable`.
4. Add a volume at `/var/lib/lyeve`, and set the health check path to `/readyz`.
5. Generate a domain on port `8080`.

### Coolify and Dokploy

- **Coolify:** add this repository as a Docker Compose resource, with the Compose location
  `/coolify/compose.yaml`. Coolify makes the domain and the secrets.
- **Dokploy:** add this repository as a Compose service with the path `container/compose.yaml`. Set
  `LYEVE_SECRET`, `DB_PASSWORD` and `PUBLIC_URL`, and send the domain to port `8080` of `lyeve`.

## Settings of the single container

| Variable | What it sets |
|---|---|
| `DATABASE_URL` | Required. A PostgreSQL, MySQL or SQL Server database |
| `LYEVE_SECRET` | Required. 32 or more random characters. A key you set by its own name, such as `ENCRYPTION_KEY`, is used in place of the one made from it |
| `PUBLIC_URL` | The `https` address people open. Render, Railway and Fly.io name it themselves. Set it for a domain of your own |
| `LYEVE_RUN` | `console`, `engine` or `content` |
| `CLIENT_IP_HEADER` | The header in which the host names the visitor. The default is `X-Forwarded-For`, and each host's file here sets its own. With a wrong one, all visitors share one rate limit |
| `LYEVE_LICENSE_KEY` | Turns on paid features |

The container also passes every [engine setting](https://lyeve.com/docs/reference/configuration/)
through. For uploads in a bucket, see
[Object storage](https://lyeve.com/docs/features/object-storage/).

The host has to end TLS in front of the container, as every host above does.

## Put a builder site online

[`site/`](site) holds the files for a site made with LyEve Builder. Copy the ones for your host
into the repository that holds your site's starter:

| Host | From Git, with a deploy hook | From GitHub Actions |
|---|---|---|
| Vercel | [`site/vercel.json`](site/vercel.json) | [`vercel.yml`](site/github-actions/vercel.yml), with `vercel.json` |
| Netlify | Nothing to copy | [`netlify.yml`](site/github-actions/netlify.yml) |
| Cloudflare Workers | [`site/wrangler.jsonc`](site/wrangler.jsonc) | [`cloudflare.yml`](site/github-actions/cloudflare.yml), with `wrangler.jsonc` |
| GitHub Pages | Not offered by GitHub | The starter carries `pages.yml` |

[Put a builder site online](https://lyeve.com/docs/builder/put-a-site-online/) has the steps.

## What has been tested

Every change runs both ways of running LyEve in Docker, through each value of `LYEVE_RUN`:
`test/container.sh` and `test/vm.sh`. Each host's file passes that host's own schema or
validator, except `fly.toml`, whose validator needs an account. `vm/user-data.sh` ran from start to
end on a clean Ubuntu 24.04. No template has been deployed on a real account of its host yet, and
the site workflows have not run against a host. If one fails for you, please
[open an issue](https://github.com/lyeve-labs/lyeve-template-deployment/issues).

## License

This repository is MIT licensed, and so are the engine and LyEve Console. The plugins in the
engine image ship under the [LyEve Plugin EULA](https://lyeve.com/legal/eula). Most of them are
free of charge with no license key.
