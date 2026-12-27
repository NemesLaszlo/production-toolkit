# HTTPS with nginx

nginx in front of your application on Linux: a certificate, HTTPS, uploads and WebSockets, step by step. It fits the guides
for a [Linux service](linux.md) and for [Docker](docker.md). About 20 minutes. On Windows, IIS does it:
[Deploy on Windows](windows-service.md#https), or your application runs [in IIS itself](iis.md).

nginx is a web server. Here it works as a **reverse proxy**: it takes the requests from the internet, does the encryption, and passes each request to
your application, which only this server can reach. So your application needs no certificate, and it is never open to the internet itself.

**You need** an application that answers on `http://127.0.0.1:8080` of the server, and a name such as `app.example.com` that leads to this
server. In a company, ask whoever manages DNS, the directory that turns names into addresses. Otherwise, buy a domain, open its DNS settings at the
company where you bought it, and create a record of the type `A` with your name and the IP address of the server. It can take some hours until everybody
sees it. `getent hosts app.example.com` on the server then prints this address.

The toolkit is in `/opt/production-toolkit`, from the first step of those guides. An application that you installed with a `service.conf` fits as well.

Apache already runs on this server? Then use it instead of nginx: [HTTPS with Apache](https-apache.md).

![The browser reaches the reverse proxy over HTTPS. The proxy passes the request to the application on 127.0.0.1, and tells it the real name and address. The direct way to the application is closed](../diagrams/reverse-proxy.png)

## 1 Install nginx

Ubuntu and Debian:

```bash
sudo apt-get update
sudo apt-get install -y nginx
sudo ufw allow 80,443/tcp                # only when ufw is your firewall
```

Rocky, AlmaLinux and RHEL. The second line allows web servers to open connections: without it, SELinux stops nginx, and the only sign
is the error 502.

```bash
sudo dnf install -y nginx
sudo setsebool -P httpd_can_network_connect 1
sudo firewall-cmd --permanent --add-service=http --add-service=https      # when firewalld is your firewall
sudo firewall-cmd --reload
sudo systemctl enable --now nginx
```

**Does your cloud have a firewall of its own?** Many have one in front of the server, often called a security group. Open the ports 80 and 443 there
too, for everybody.

**It worked when** `http://app.example.com` shows the welcome page of nginx, or the test page of your system, in a browser on your own computer. Do
not go on before you see it: Let's Encrypt takes the same way in step 2.

## 2 Get a certificate

A certificate proves to a browser that this server may use the name. It has two parts: the certificate itself, which everybody may see, and a private
key, which stays on the server.

![certbot on your server asks Let's Encrypt for a certificate. Let's Encrypt looks in DNS where the name leads, asks a question at port 80 of this server, and sends the certificate. certbot writes fullchain.pem and privkey.pem into /etc/letsencrypt/live, and nginx or Apache shows the certificate to every browser. certbot looks twice a day, renews it in time, and lets the web server read the new one](../diagrams/certificate.png)

**For a name on the internet**, Let's Encrypt gives you one without cost, and a timer renews it. The server has to be reachable on port 80.
Install `certbot` and `python3-certbot-nginx` with `apt-get`, or on Rocky and AlmaLinux with `dnf` after `sudo dnf install -y epel-release`.
Then, before step 3:

```bash
sudo certbot certonly --nginx -d app.example.com --deploy-hook "systemctl reload nginx"
```

certbot asks for a mail address, which some versions let you leave out with Enter, and whether you accept the terms of Let's Encrypt: answer `Y`. When it asks
whether it may give your address to somebody else, `N` is fine. **It worked when** it says `Successfully received certificate`, with the paths of the
two files for step 3.

**From your company**, you get a certificate and a key. The file `fullchain.pem` has to hold the certificate first, and the ones of the
issuer after it. Put them into a folder that only root can open:

```bash
sudo install -d -m 700 /etc/ssl/my-app
sudo install -m 600 fullchain.pem privkey.pem /etc/ssl/my-app/
```

## 3 Copy the configuration

[`reverse-proxy/nginx/app.conf`](../../reverse-proxy/nginx/app.conf) has everything that an application needs from nginx: HTTPS with current
TLS only, WebSockets, uploads up to 50 MB, and the headers with the real address of a visitor. It has four places to fill in. Change the
right side of these lines:

```bash
sed -e 's|__SERVER_NAME__|app.example.com|g' \
    -e 's|__UPSTREAM__|127.0.0.1:8080|g' \
    -e 's|__CERTIFICATE__|/etc/letsencrypt/live/app.example.com/fullchain.pem|g' \
    -e 's|__CERTIFICATE_KEY__|/etc/letsencrypt/live/app.example.com/privkey.pem|g' \
    /opt/production-toolkit/reverse-proxy/nginx/app.conf | sudo tee /etc/nginx/conf.d/my-app.conf > /dev/null
sudo nginx -t && sudo systemctl enable nginx && sudo systemctl reload nginx
```

With a certificate of your company, the two paths are `/etc/ssl/my-app/fullchain.pem` and `/etc/ssl/my-app/privkey.pem`. `nginx -t` reads the
file first. When it finds a mistake, it names the line, and the running nginx stays as it is.

## 4 Tell your application

Every request seems to come over HTTP from the server itself now. nginx sends the real values in headers, and your application has to be told
to trust them. Without that, expect endless redirects and links with `http://`:

| Framework | What to do |
|---|---|
| ASP.NET Core | Set the variable `ASPNETCORE_FORWARDEDHEADERS_ENABLED=true` |
| Spring Boot | Set the variable `SERVER_FORWARD_HEADERS_STRATEGY=framework` |
| Express | In the code: `app.set('trust proxy', 'loopback')`. In a container, write `'uniquelocal'` in the place of `'loopback'`, because the request comes from the Docker network |
| FastAPI with uvicorn | For a Linux service, nothing: uvicorn trusts `127.0.0.1`. In a container, set the variable `FORWARDED_ALLOW_IPS=*` |
| Flask | In the code: `from werkzeug.middleware.proxy_fix import ProxyFix`, then `app.wsgi_app = ProxyFix(app.wsgi_app, x_for=1, x_proto=1, x_host=1)` |
| Django | In `settings.py`: `SECURE_PROXY_SSL_HEADER = ("HTTP_X_FORWARDED_PROTO", "https")` |

Where does a variable go?

| Your application is | Write | Then run |
|---|---|---|
| A Linux service | One more line `Environment=NAME=value` in `/etc/systemd/system/my-app.service` | `sudo systemctl daemon-reload`, then `sudo systemctl restart my-app` |
| A container with Compose | One more line `NAME: value` below `environment:` in `compose.yaml`, with quotes around a `*` | `sudo docker compose up --detach --wait` in `/opt/my-app` |
| Installed with a `service.conf` | One more line `ENV=NAME=value` | `sudo ./toolkit.sh install my-app` in `/opt/production-toolkit` |

This is safe only while nobody gets around nginx. A program on the server has to listen on `127.0.0.1`. A container listens on `0.0.0.0` inside, and the
`127.0.0.1` in the line `ports:` of `compose.yaml` closes it to the outside. The guides set it up like this.

### In detail: the headers

nginx sends the public name in `Host`, the word `https` in `X-Forwarded-Proto`, and the address of the visitor in `X-Forwarded-For`. It replaces what
the visitor sent in these headers. So nobody can pretend to have another address, as long as the application believes only nginx. The name of each
header, and what changes with a load balancer in front: [What the application must know](../reverse-proxy.md#what-the-application-must-know).

## 5 Look from outside

Do this on **your own computer**, and not on the server. On Windows, write `curl.exe` in the place of `curl`:

```text
curl -i http://app.example.com/health
curl -i https://app.example.com/health
curl --max-time 5 http://app.example.com:8080/health
```

**It worked when** the first one begins with `301` and has a line `Location: https://...`, the second one begins with `200`, and the third one fails,
because nobody gets around nginx. `https://app.example.com` now opens in a browser, without a warning.

With Let's Encrypt, try the renewal once on the server: `sudo certbot renew --dry-run`. `systemctl list-timers` has to show a timer for
certbot. When there is none: `sudo systemctl enable --now certbot-renew.timer`. A certificate of your company does not renew
itself: write its end into the calendar of the team. For the next one, repeat the two lines of step 2, and `sudo systemctl reload nginx`.

**The next page:** [Go live on Linux](go-live-linux.md). Did you install the application with a `service.conf`? Then go on with the backup instead:
[for a program](../production/linux.md#8-backup-and-restore), or [for a container](../production/docker.md#6-backup).

### In detail: the same with old TLS

TLS is the encryption of HTTPS. Its versions 1.0 and 1.1 are not safe any more, and the configuration refuses them. The third line shows it.
The commands are for another computer with Linux:

```bash
curl -sI http://app.example.com | grep -i location                      # https://app.example.com/
curl -sI https://app.example.com | head -1                              # 200, or what your application answers
curl -s --ciphers DEFAULT@SECLEVEL=0 --tls-max 1.1 https://app.example.com || echo "refused, good"
curl -s --max-time 5 http://app.example.com:8080 || echo "closed, good"
```

## 6 Later: only HTTPS

When all of this has worked for some days, tell browsers to use nothing but HTTPS for this name. They remember it for a year, also when HTTPS
breaks, so be sure:

```bash
sudo sed -i 's|# add_header Strict-Transport-Security|add_header Strict-Transport-Security|' /etc/nginx/conf.d/my-app.conf
sudo nginx -t && sudo systemctl reload nginx
```

## Remove it

```bash
sudo rm /etc/nginx/conf.d/my-app.conf
sudo systemctl reload nginx
```

The certificate stays. With Let's Encrypt, remove it with `sudo certbot delete --cert-name app.example.com`, otherwise the renewal fails
later. A certificate of your company, with its key, is in `/etc/ssl/my-app`. Close the ports again when nothing else uses them.

## When it does not work

| You see | Do this |
|---|---|
| 502 | Does `curl http://127.0.0.1:8080` work on the server? If yes, on the RHEL family it is the line with `setsebool` in step 1 |
| 413 at an upload | It is larger than `client_max_body_size` |
| 504 after 5 minutes | The request was silent for too long. Let the work run in the background, or raise `proxy_read_timeout` |
| The welcome page of nginx | The name in the browser is not the one in `server_name` |
| `cannot load certificate` | The path in step 3 is wrong, or the certificate of step 2 is not there yet |
| certbot: "Timeout during connect" | Port 80 cannot be reached from the internet: DNS, the firewall, or the one of your cloud |

A load balancer in front, and more about the headers: [Reverse proxy](../reverse-proxy.md).

Not tested here: a certificate from Let's Encrypt and its renewal, SELinux, the firewall commands, and the installation of the packages. nginx, this
configuration and everything else on this page are tested on Ubuntu, Debian and Rocky Linux at every change.
