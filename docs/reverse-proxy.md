# Reverse proxy

An application should not face the internet itself. nginx, Apache or IIS in front of it takes care of HTTPS, the ports 80
and 443, upload limits and slow clients, and the application needs no special rights.

![The proxy ends HTTPS, replaces forged headers and passes the request to 127.0.0.1. The direct way is closed](diagrams/reverse-proxy.png)

| | File | Oldest version |
|---|---|---|
| nginx | [`reverse-proxy/nginx/app.conf`](../reverse-proxy/nginx/app.conf) | 1.18 (Ubuntu 22.04) |
| Apache | [`reverse-proxy/apache/app.conf`](../reverse-proxy/apache/app.conf) | 2.4.47 (Ubuntu 22.04, RHEL 9) |
| IIS | [`reverse-proxy/iis`](../reverse-proxy/iis) | Windows Server 2022, tested on 2025 |

All of them do the same: HTTP goes to HTTPS, TLS 1.2 and 1.3, WebSockets, 50 MB per upload, 5 minutes of silence before a
connection is closed, and no [frames in other sites](#security-headers). On Linux, take nginx unless Apache already runs on
the server. On Windows, take IIS.

For several servers, [`reverse-proxy/haproxy`](../reverse-proxy/haproxy/haproxy.cfg) is a load balancer in front of them:
[Several servers](production/several-servers.md).

## First: close the direct way

The proxy only protects what cannot be reached around it. Let the application listen on `127.0.0.1`, not on all
addresses. For a container that means publishing the port as `127.0.0.1:8080:80`. With `8080:80` it is open to the
network, **even when ufw blocks the port**: Docker adds its own firewall rules, which come first.

## Set up nginx

```bash
sudo apt-get install nginx        # Debian, Ubuntu
sudo dnf install nginx            # RHEL, Rocky, AlmaLinux

sed -e 's|__SERVER_NAME__|app.example.com|g' \
    -e 's|__UPSTREAM__|127.0.0.1:8080|g' \
    -e 's|__CERTIFICATE__|/etc/ssl/app/fullchain.pem|g' \
    -e 's|__CERTIFICATE_KEY__|/etc/ssl/app/privkey.pem|g' \
    reverse-proxy/nginx/app.conf | sudo tee /etc/nginx/conf.d/app.conf > /dev/null

sudo nginx -t && sudo systemctl enable --now nginx && sudo systemctl reload nginx
```

## Set up Apache

With an explanation of each step, a certificate and the way to remove it: [HTTPS with Apache by hand](by-hand/https-apache.md).

```bash
# Debian, Ubuntu
sudo apt-get install apache2
sudo a2enmod ssl headers proxy proxy_http rewrite
target=/etc/apache2/sites-available/app.conf

# RHEL, Rocky, AlmaLinux: the modules are on when the packages are installed
sudo dnf install httpd mod_ssl
target=/etc/httpd/conf.d/app.conf

sed -e 's|__SERVER_NAME__|app.example.com|g' \
    -e 's|__UPSTREAM__|127.0.0.1:8080|g' \
    -e 's|__CERTIFICATE__|/etc/ssl/app/fullchain.pem|g' \
    -e 's|__CERTIFICATE_KEY__|/etc/ssl/app/privkey.pem|g' \
    reverse-proxy/apache/app.conf | sudo tee "$target" > /dev/null

# Debian, Ubuntu
sudo a2ensite app && sudo apache2ctl configtest && sudo systemctl restart apache2

# RHEL, Rocky, AlmaLinux
sudo httpd -t && sudo systemctl enable httpd && sudo systemctl restart httpd
```

## Set up IIS

IIS passes requests on with two modules from Microsoft, URL Rewrite and Application Request Routing.
[Step 7 of the Windows guide](production/windows.md#7-https-with-iis) has the commands that install them and bring a
certificate. Then, in PowerShell as administrator:

```powershell
.\reverse-proxy\iis\setup.ps1 -ServerName app.example.com -Upstream 127.0.0.1:8080 -Thumbprint 1A2B...
```

`setup.ps1` creates a site for this name that holds nothing but a [`web.config`](../reverse-proxy/iis/web.config), with an
application pool of its own. It switches off TLS 1.0 and 1.1 for this name, whatever the rest of the server allows. Run it
again to change a value, or with the thumbprint of the next certificate. Other sites stay as they are, except that Application
Request Routing has some settings only once for the whole server: the timeout, that the application gets the host name of the
request, that the host name in the headers of its answers is not rewritten, and that the module does not add headers of its own. If other sites
on this server already use the module, compare them with the beginning of `setup.ps1` first.

## RHEL family: SELinux and the firewall

SELinux does not let a web server open connections, and the only sign is the error 502 or 503. This allows it, for nginx
too:

```bash
sudo setsebool -P httpd_can_network_connect 1
sudo firewall-cmd --permanent --add-service=http --add-service=https && sudo firewall-cmd --reload
```

## Certificates

The certificate file holds your certificate first and the intermediates after it. Without the intermediates, browsers
often work and programs fail. The key belongs to root with mode 600: the server reads it before it gives up its rights.

[Let's Encrypt](https://certbot.eff.org) certificates are renewed by a timer, but the server only uses the new one after
a reload:

```bash
sudo certbot certonly --nginx -d app.example.com --deploy-hook "systemctl reload nginx"
```

Run it while nginx still has its default configuration, because `app.conf` does not load without the files. It needs the
packages `certbot` and `python3-certbot-nginx`; for Apache, use `--apache` and `python3-certbot-apache`. The files are
then `/etc/letsencrypt/live/app.example.com/fullchain.pem` and `privkey.pem`.

## What the application must know

Behind a proxy, every request seems to come over HTTP from `127.0.0.1`. The real values are in headers:

| Header | Value |
|---|---|
| `Host`, `X-Forwarded-Host` | Your public name, whatever name the client sent. Otherwise somebody could get their own address into a mail for a new password |
| `X-Forwarded-Proto` | `https` |
| `X-Forwarded-For`, `X-Real-IP` | The address of the client |

Most frameworks ignore them until they are told to trust the proxy: `UseForwardedHeaders` in ASP.NET Core,
`app.set('trust proxy', 'loopback')` in Express, `ProxyFix` in Flask, `SECURE_PROXY_SSL_HEADER` in Django. Without that,
expect redirect loops, links with `http://` and one address for all users in the log.

**These files replace `X-Forwarded-For`.** Most examples on the internet append to it (`$proxy_add_x_forwarded_for`).
The header then starts with whatever the client sent, and an application that reads the first entry believes it: anybody
gets around an address filter or a login limit.

### Another proxy in front

Behind a load balancer or a CDN, the address of the client is that of the balancer. Name the balancer, and only that,
so that its header counts. For nginx, at the top of `app.conf`:

```nginx
set_real_ip_from  10.0.0.5;
real_ip_header    X-Forwarded-For;
real_ip_recursive on;
```

For Apache, inside the virtual host for port 443, with the module `remoteip` (`sudo a2enmod remoteip`):

```apache
RemoteIPHeader        X-Forwarded-For
RemoteIPInternalProxy 10.0.0.5
```

## Security headers

Some headers of an answer tell the browser what a page may do. The proxy sends the first one here, and the second once you
switch it on. The others are up to the application, and so are all of them in Kubernetes: the Gateway adds none.

| Header | Who sends it | What it does |
|---|---|---|
| `X-Frame-Options` | the proxy, as `SAMEORIGIN`, when the application does not | Other sites cannot show the application in a frame and trick users into clicks they do not see |
| `Strict-Transport-Security` | the proxy, once you switch it on | Browsers use HTTPS only. Switch it on when HTTPS has worked for some days, unless the application sends it already |
| `Content-Security-Policy` | the application | Says where scripts, styles and pictures may come from. The strongest one against foreign scripts, and the one that needs testing |
| `X-Content-Type-Options: nosniff` | the application | The browser believes the stated type of a file, which matters for uploads that users can open |
| `Referrer-Policy` | the application | Which part of an address other sites get to see |

**Is the application meant to be embedded in another site?** Then let it send
`Content-Security-Policy: frame-ancestors 'self' https://portal.example.com` with the sites that may do so. Browsers follow it
and ignore `X-Frame-Options`. Or switch it off in the proxy: remove the marked lines for nginx or Apache, and use
`-AllowFrames` for IIS.

**IIS:** every run of `setup.ps1` writes `web.config` anew, also the one after a certificate renewal. Changes made by hand in the
site are lost then. Use the switches `-Hsts` and `-AllowFrames`, and with win-acme add them to `--scriptparameters`.

In nginx, an `add_header` inside a `location` switches off all those outside of it. Repeat them there.

Two sites check the headers of a public address: [Mozilla Observatory](https://developer.mozilla.org/en-US/observatory) and
[securityheaders.com](https://securityheaders.com).

## Limits to adapt

| Limit | nginx | Apache | IIS |
|---|---|---|---|
| Upload size | `client_max_body_size` | the number of bytes in the first `RewriteCond` | `maxAllowedContentLength` in `web.config` |
| Silence before a connection is closed | `proxy_read_timeout`, `proxy_send_timeout` | `timeout=` in `ProxyPass` | `/timeout` in `setup.ps1` |

Keep the upload limit a little above that of the application, so that users see its message and not the plain 413 of the
server. A WebSocket on which nobody talks is closed after 5 minutes too: let the application send a ping every minute
or so.

**Apache ignores `LimitRequestBody` for a proxied application**, although many guides use it. The tests of this
repository sent 60 MB through a limit of 50 MB. The rules in `app.conf` work, and refuse uploads that do not state their
size.

## Problems

| What you see | What to do |
|---|---|
| 502 or 503 | Does `curl http://127.0.0.1:8080` work on the server? If yes, on the RHEL family it is SELinux, see above. |
| 504 after 5 minutes | The request took longer without sending anything. Raise the timeout, or better, let the work run in the background. |
| 413 | The upload limit, see above. |
| 411 (Apache, IIS) | The client did not state the size of its upload. The comment in `app.conf` or `web.config` says which lines do this. |
| 502.3 (IIS) | The application does not answer. Does `curl.exe http://127.0.0.1:8080` work on the server? |
| 500.50 or 500.52 (IIS) | URL Rewrite may not set a header. Run `setup.ps1` again, which allows it. |
| WebSockets fall back to polling | Another proxy in front does not pass on the upgrade. |
| The welcome page appears | The name in the browser is not `server_name`, or on Ubuntu the default site is still on: remove `/etc/nginx/sites-enabled/default`, or run `sudo a2dissite 000-default`. |
| Server-sent events arrive in blocks (nginx) | Let the application send the header `X-Accel-Buffering: no`. |

## Tests

`tests/reverse-proxy.sh` starts both servers in Docker, in the oldest supported version and a current one, and checks
the redirect, TLS, the headers (forged ones too), frames, compressed and streamed answers, a WebSocket and the upload limit from the outside.
`tests/windows/Iis.Tests.ps1` installs IIS on a machine for tests and runs the same checks against it.
