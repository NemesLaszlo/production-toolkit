# HTTPS with Apache

Apache in front of your application on Linux: a certificate, HTTPS, uploads and WebSockets, step by step. Take this page when Apache
already runs on the server, or when you know it better. Otherwise [nginx](https.md) is the simpler choice. It fits the guides for a
[Linux service](linux.md) and for [Docker](docker.md). About 20 minutes.

Apache is a web server. Here it works as a **reverse proxy**: it takes the requests from the internet, does the encryption, and passes each request to
your application, which only this server can reach. So your application needs no certificate, and it is never open to the internet itself.

**You need** an application that answers on `http://127.0.0.1:8080` of the server, and a name such as `app.example.com` that leads to this
server. In a company, ask whoever manages DNS, the directory that turns names into addresses. Otherwise, buy a domain, open its DNS settings at the
company where you bought it, and create a record of the type `A` with your name and the IP address of the server. It can take some hours until everybody
sees it. `getent hosts app.example.com` on the server then prints this address.

The toolkit is in `/opt/production-toolkit`, from the first step of those guides. An application that you installed with a `service.conf` fits as well.

The commands differ between the two families of Linux. Take the block for yours.

![The browser reaches the reverse proxy over HTTPS. The proxy passes the request to the application on 127.0.0.1, and tells it the real name and address. The direct way to the application is closed](../diagrams/reverse-proxy.png)

## 1 Install Apache

It is called `apache2` on one family, and `httpd` on the other. The restart also interrupts other sites of this Apache for a moment.

Ubuntu and Debian:

```bash
sudo apt-get update
sudo apt-get install -y apache2
sudo a2enmod ssl headers proxy proxy_http rewrite
sudo systemctl restart apache2
sudo ufw allow 80,443/tcp                # only when ufw is your firewall
```

Rocky, AlmaLinux and RHEL. The second line allows web servers to open connections: without it, SELinux stops Apache, and the only sign
is the error 503.

```bash
sudo dnf install -y httpd mod_ssl
sudo setsebool -P httpd_can_network_connect 1
sudo firewall-cmd --permanent --add-service=http --add-service=https      # when firewalld is your firewall
sudo firewall-cmd --reload
sudo systemctl enable httpd
sudo systemctl restart httpd
```

**Does this Apache already have a site?** `sudo httpd -S` (`sudo apache2ctl -S` on Ubuntu and Debian) lists all of them. On Rocky,
AlmaLinux and RHEL, a site that is only a folder, without a `<VirtualHost>` of its own, is not in this list. **It would disappear in step 2 or 3:**
as soon as there is one virtual host for port 80, Apache gives it all requests. Give the old site its own one first, in
`/etc/httpd/conf.d/00-existing.conf`:

```apache
<VirtualHost *:80>
    ServerName www.example.com
    DocumentRoot /var/www/html
</VirtualHost>
```

**Does your cloud have a firewall of its own?** Many have one in front of the server, often called a security group. Open the ports 80 and 443 there
too, for everybody.

**It worked when** `http://app.example.com` shows the default page of Apache, or the site that was there before, in a browser on your own computer. Do
not go on before you see it: Let's Encrypt takes the same way in step 2.

## 2 Get a certificate

A certificate proves to a browser that this server may use the name. It has two parts: the certificate itself, which everybody may see, and a private
key, which stays on the server.

**From your company**, you get a certificate and a key. The file `fullchain.pem` has to hold the certificate first, and the ones of the
issuer after it. Put them into a folder that only root can open:

```bash
sudo install -d -m 700 /etc/ssl/my-app
sudo install -m 600 fullchain.pem privkey.pem /etc/ssl/my-app/
```

![certbot on your server asks Let's Encrypt for a certificate. Let's Encrypt looks in DNS where the name leads, asks a question at port 80 of this server, and sends the certificate. certbot writes fullchain.pem and privkey.pem into /etc/letsencrypt/live, and nginx or Apache shows the certificate to every browser. certbot looks twice a day, renews it in time, and lets the web server read the new one](../diagrams/certificate.png)

**For a name on the internet**, Let's Encrypt gives you one without cost, and a timer renews it. The server has to be reachable on port 80. Install
`certbot` and `python3-certbot-apache` with `apt-get`, or on Rocky and AlmaLinux with `dnf` after `sudo dnf install -y epel-release`. certbot asks for
a mail address, which some versions let you leave out with Enter, and whether you accept the terms of Let's Encrypt: answer `Y`. When it asks whether it may give
your address to somebody else, `N` is fine. **It worked when** it says `Successfully received certificate`, with the paths of the two files for step
3.

Do this before step 3.

Ubuntu and Debian:

```bash
sudo certbot certonly --apache -d app.example.com --deploy-hook "systemctl reload apache2"
```

Rocky, AlmaLinux and RHEL. certbot needs a virtual host for port 80 there, so the first lines create a small one. Step 3 replaces it.

```bash
printf '<VirtualHost *:80>\n    ServerName app.example.com\n</VirtualHost>\n' | sudo tee /etc/httpd/conf.d/my-app.conf > /dev/null
sudo systemctl reload httpd
sudo certbot certonly --apache -d app.example.com --deploy-hook "systemctl reload httpd"
```

## 3 Copy the configuration

[`reverse-proxy/apache/app.conf`](../../reverse-proxy/apache/app.conf) has everything that an application needs from Apache: HTTPS with
current TLS only, WebSockets, uploads up to 50 MB, and the headers with the real address of a visitor. It has four places to fill in. Change
the right side of these lines. With a certificate of your company, the two paths are `/etc/ssl/my-app/fullchain.pem` and
`/etc/ssl/my-app/privkey.pem`.

Ubuntu and Debian:

```bash
sed -e 's|__SERVER_NAME__|app.example.com|g' \
    -e 's|__UPSTREAM__|127.0.0.1:8080|g' \
    -e 's|__CERTIFICATE__|/etc/letsencrypt/live/app.example.com/fullchain.pem|g' \
    -e 's|__CERTIFICATE_KEY__|/etc/letsencrypt/live/app.example.com/privkey.pem|g' \
    /opt/production-toolkit/reverse-proxy/apache/app.conf | sudo tee /etc/apache2/sites-available/my-app.conf > /dev/null
sudo a2ensite my-app
sudo apache2ctl configtest && sudo systemctl reload apache2
```

Rocky, AlmaLinux and RHEL:

```bash
sed -e 's|__SERVER_NAME__|app.example.com|g' \
    -e 's|__UPSTREAM__|127.0.0.1:8080|g' \
    -e 's|__CERTIFICATE__|/etc/letsencrypt/live/app.example.com/fullchain.pem|g' \
    -e 's|__CERTIFICATE_KEY__|/etc/letsencrypt/live/app.example.com/privkey.pem|g' \
    /opt/production-toolkit/reverse-proxy/apache/app.conf | sudo tee /etc/httpd/conf.d/my-app.conf > /dev/null
sudo httpd -t && sudo systemctl reload httpd
```

The test before the reload reads the file first. When it finds a mistake, it names the line, and the running Apache stays as it is. A warning
about the "fully qualified domain name" does no harm.

## 4 Tell your application

It has to trust the headers with the real address of a visitor. This is the same as with nginx: [step 4 there](https.md#4-tell-your-application)
has the setting for each framework, and says where to write a variable.

## 5 Look from outside

Do this on **your own computer**, and not on the server. On Windows, write `curl.exe` in the place of `curl`:

```text
curl -i http://app.example.com/health
curl -i https://app.example.com/health
curl --max-time 5 http://app.example.com:8080/health
```

**It worked when** the first one begins with `301` and has a line `Location: https://...`, the second one begins with `200`, and the third one fails,
because nobody gets around Apache. `https://app.example.com` now opens in a browser, without a warning.

With Let's Encrypt, try the renewal once on the server: `sudo certbot renew --dry-run`. `systemctl list-timers` has to show a timer for
certbot. When there is none: `sudo systemctl enable --now certbot-renew.timer`. A certificate of your company does not renew
itself: write its end into the calendar of the team. For the next one, repeat the two lines of step 2, and reload Apache.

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
breaks, so be sure.

Ubuntu and Debian:

```bash
sudo sed -i 's|# Header always set Strict-Transport-Security|Header always set Strict-Transport-Security|' /etc/apache2/sites-available/my-app.conf
sudo apache2ctl configtest && sudo systemctl reload apache2
```

Rocky, AlmaLinux and RHEL:

```bash
sudo sed -i 's|# Header always set Strict-Transport-Security|Header always set Strict-Transport-Security|' /etc/httpd/conf.d/my-app.conf
sudo httpd -t && sudo systemctl reload httpd
```

## Remove it

Ubuntu and Debian:

```bash
sudo a2dissite my-app
sudo rm /etc/apache2/sites-available/my-app.conf
sudo systemctl reload apache2
```

Rocky, AlmaLinux and RHEL:

```bash
sudo rm /etc/httpd/conf.d/my-app.conf
sudo systemctl reload httpd
```

The certificate stays. With Let's Encrypt, remove it with `sudo certbot delete --cert-name app.example.com`, otherwise the renewal fails
later. A certificate of your company, with its key, is in `/etc/ssl/my-app`. Close the ports again when nothing else uses them.

## When it does not work

| You see | Do this |
|---|---|
| 503 | Does `curl http://127.0.0.1:8080` work on the server? If yes, on the RHEL family it is the line with `setsebool` in step 1 |
| 413 at an upload | It is larger than the number of bytes in the first `RewriteCond` |
| 411 at an upload | The client does not say how large it is. The comment in the file names the two lines that do this |
| The welcome page of Apache, or another site | The name in the browser is not the one in `ServerName`. `sudo httpd -S` or `sudo apache2ctl -S` shows which site answers for which name |
| HTTP shows the welcome page of Apache, and HTTPS works | On Ubuntu and Debian, when the server itself is called `app.example.com`: the site that Apache brings along answers first. When nothing else needs it: `sudo a2dissite 000-default && sudo systemctl reload apache2` |
| `Invalid command 'SSLEngine'`, or `'RequestHeader'` | A module is missing: the line with `a2enmod` in step 1 |
| `SSLCertificateFile: file ... does not exist` | The path in step 3 is wrong, or the certificate of step 2 is not there yet |
| certbot: "Unable to find a virtual host listening on port 80" | The first lines for the RHEL family in step 2 |

More about the headers and the limits, and a load balancer in front: [Reverse proxy](../reverse-proxy.md).

Not tested at every change: the certificate from Let's Encrypt, SELinux, the firewall commands, and the installation of the packages. The certificate
and its renewal were tried once by hand with a test server of Let's Encrypt. Everything else on this page is tested on Ubuntu, Debian and
Rocky Linux at every change.
