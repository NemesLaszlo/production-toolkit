# Plan the infrastructure

An application is never alone. It has a database, it sends mails, and users want to sign in with the account they already have. This page shows
these parts as pictures: which ones there are, how they are connected, and what changes between the network of a client and your own.

Read it before you order servers. Afterwards you can draw the picture of your own application, and you know what to ask the others for.

| You want to know | Go to |
|---|---|
| Which parts an application can have | [The parts](#the-parts) |
| How it looks in the network of a client, only for people inside | [At a client](#at-a-client-on-premises) |
| The same, but users also come from the internet | [At a client, open to the internet](#at-a-client-and-open-to-the-internet) |
| How it looks when your company runs it, in its own closed network | [Hosted by your company](#hosted-by-your-company) |
| Where the accounts of the users are, and how Active Directory or LDAP comes in | [Sign-in](#sign-in) |
| Where the database belongs | [The internal database](#the-internal-database) |

**Three places where it can run.** The application is the same in all of them. What changes is who may reach it, and who does the work:

| | At a client, only inside | At a client, open to the internet | Hosted by your company |
|---|---|---|---|
| **Users come from** | The network of the client | Inside, and from the internet | The internet, and your own office |
| **The door for them** | The reverse proxy on the server | A second reverse proxy in the DMZ | The reverse proxy or a load balancer |
| **Users inside sign in with** | Active Directory or LDAP of the client | Active Directory or LDAP of the client | Active Directory or LDAP of **your** company |
| **Users from outside sign in with** | There are none | An account in the user store of the application | An account in the user store of the application |
| **Who updates it** | The client | The client, and quickly: everybody can reach it | You |
| **Who saves the data** | The client | The client | You |

**What we recommend for all three:** an application uses the directory, the databases and the files of the network in which it runs. Public services, such as one for mail, are fine too. Hosted by you, it does not
reach into the network of a client: no Active Directory, no identity provider, no database there. That would need
a door into a network that is not yours, and a mistake there would be your fault. The sign-in in this table is a good way to begin, and not the only one: [how to decide](#which-way-fits).

**How to read the arrows.** In the pictures of servers and networks, an arrow starts at the side that **opens** the connection. The answer comes back through the same
connection and has no arrow. So each arrow that goes from one computer to another is one line in the request to the firewall team. A dashed box is a part that not every
application needs.

## The parts

![Users and the monitoring reach the reverse proxy over HTTPS 443, and it passes the requests to the application on port 8080 of the same server. Administrators and the pipeline reach the server over SSH or Remote Desktop. The application opens connections to an identity provider, a directory, its internal database, a cache, a file storage, a mail server and other systems. The browser also reaches the identity provider itself](diagrams/infrastructure.png)

| Part | What it is for | Do you need it? | In this toolkit |
|---|---|---|---|
| **Reverse proxy** | The only door for users. It holds the certificate | Yes, for every application with users | [nginx, Apache, IIS](reverse-proxy.md) |
| **Your application** | One program, or a website and a job that runs in the background | Yes | [Deploy your first app](first-app.md) |
| **Internal database** | What your application itself has to remember: users, settings, orders | Nearly always | [The internal database](#the-internal-database) |
| **File storage** | Uploads and reports. A folder for one server, a share or object storage such as S3 for several | When users upload something | [Several servers](production/several-servers.md#2-is-the-application-ready) |
| **Cache** | What several servers must know at the same time, such as sessions | With several servers | [Several servers](production/several-servers.md#2-is-the-application-ready) |
| **Directory** or **identity provider** | Your own users sign in with the account they have in the company that runs the application | When this company has one | [Sign-in](#sign-in) |
| **User store** | The accounts of users from outside. A part of the internal database, or a database of its own | When people from outside use it | [Users from outside](#users-from-outside-the-user-store) |
| **Mail server** | Invitations, reports, alerts | Often | [The firewall list](production/company.md#2-the-list-for-the-firewall) |
| **Other systems** | Data that belongs to somebody else in the same network, or a public service. Hosted by you, never a system in the network of a client | Depends on what it does | |
| **Monitoring** | Asks from outside whether the application works | Yes | [Monitoring](operations.md#monitoring) |

**Internal database and other systems are two different things.** The internal database belongs to your application: only your application writes into it, and an update may
change its tables. Another system belongs to somebody else. At a client on-premises, this can be a database of the client. Use an account there that can only do what your application needs, best only read, and never put your own
tables into it. Hosted by you, the application does not reach a database of a client: [the client sends the data](#when-you-need-data-of-a-client).

### In detail: one build, and settings for the rest

The same version of your application should fit every picture on this page. What differs is in the settings, never in the code:

| Setting | One small server | At a client | Hosted by you |
|---|---|---|---|
| Database | SQLite, or PostgreSQL next to it | The database server of the client | A database service with a second copy |
| Files | A folder | A folder or a share | S3 or Azure Blob |
| Sign-in | The user store | Active Directory or LDAP of the client. The user store for others | Your own Active Directory or LDAP. The user store for all others |
| Sessions and cache | In memory | In memory, or in the database | Redis |
| Mail | Any mail service | The relay of the client | A mail service |

For each line, your application needs one setting that says which kind it is, and the address and password that belong to it. [Prepare your application](prepare-app.md) shows how it reads them.

## At a client (on-premises)

On-premises means that the application runs on servers of the client, and people of the client install and update it. You deliver a package and a guide.

![Everything is inside the network of the client. Users reach the reverse proxy on the application server. The application reaches the database server, a file share, the domain controller, the mail relay, and the backup and logs of the client. The monitoring of the client asks the reverse proxy. The administrator of the client downloads your release and installs it. Connections to the internet go through a proxy. No arrow comes in from outside](diagrams/on-premises.png)

**What is different from your own servers:**

- **You cannot look at it.** When something is wrong, you get a log and a description. So the log has to say what is wrong, `/health/ready` has to name the part that fails in the log, and the
  version has to be easy to find. No passwords and no personal data in the log: it will be sent to you by mail.
- **The client decides about the rest:** which database server, which certificate, when to update. Write down what you need, with versions.
- **There may be no internet.** Then the application must not need any: no fonts from other servers, no license check that stops everything. The package holds all that belongs to
  it. See [servers without internet](production/company.md#6-servers-without-internet).
- **Versions get old.** A client can jump from version 2 to version 5. The update of the database has to work across all versions in between.
- **The account of the application** can be one of the domain. On Windows, a managed service account (gMSA) signs in to SQL Server and to file shares, and nobody has to keep its password:
  [Accounts](windows.md#accounts).

**What belongs into your delivery:**

| | |
|---|---|
| The package or image | With a version, and a checksum so that the client can see that it arrived complete |
| What it needs | Processor, memory, disk, operating system, database with its versions |
| The list of connections | From, to, port, what for. [An example to copy](production/company.md#2-the-list-for-the-firewall) |
| The guide | Install, update, go back, save, restore |
| The settings | Each one with an example, and which of them are secret |
| What it stores | Which personal data, where, and how to delete it. Somebody will ask |

[In a company](production/company.md) goes through all of this step by step, also for the side of the client.

## At a client, and open to the internet

The servers still belong to the client, but some users are not in its network: customers, partners, or people of another company. Then the application needs a door to the internet, and that
door must not lead straight into the internal network.

![The network of the client with two parts. In the DMZ is a reverse proxy, the only door from the internet. Behind it, the application server has its own reverse proxy and the application. Users outside reach the proxy in the DMZ over 443, and this proxy reaches the application server over 443. Users inside go to the application server directly. The database server, the user store with the accounts of users from outside, the file share, the domain controller for the users inside, the mail relay, backup and logs are only reached by the application](diagrams/on-premises-internet.png)

**The word:** a *DMZ* is a small network between the internet and the internal network, with a firewall on both sides. A server in it can be reached from outside, and can reach only what somebody has
opened for it. Somebody who breaks into this server is still not inside.

1. **The outer firewall** lets the internet reach the proxy in the DMZ on port 443, and nothing else.
2. **The inner firewall** lets this proxy reach the application server on port 443, and nothing else. No database, and no Active Directory.
3. **The application server** is set up as [at a client](#at-a-client-on-premises), with its own reverse proxy. So the way between the two is encrypted, and people inside do not need the DMZ.

**What to do on top of the setup inside:**

- **Do you need the door at all?** When only employees of the client work from outside, their VPN is simpler and safer. The application then stays inside, as in the picture before.
- **Two kinds of accounts.** People inside sign in with Active Directory, users from outside with an account in [the user store](#users-from-outside-the-user-store). The form for Active Directory only answers inside. On the
  internet, anybody could guess passwords with it, and lock the accounts of the company.
- **One name for both ways,** such as `app.example.com`. Inside, the DNS of the client answers with the address of the application server, outside with the one of the DMZ. Links then work everywhere.
- **Two proxies stand in a row now.** The application server has to know the address of the first one, and trust only this one. Otherwise all users seem to come from one address, or somebody can invent theirs: [Another proxy in front](reverse-proxy.md#another-proxy-in-front).
- **Administrators never come in this way.** SSH and Remote Desktop stay inside, and pages for administrators too, when the application has some.
- **Updates cannot wait.** Agree with the client who installs a security update, and within how many days.
- **A limit for each address,** so that nobody can send thousands of requests. The configurations in this toolkit do not set one: in nginx it is `limit_req`, in IIS "Dynamic IP Restrictions".
- **The monitoring** asks from inside *and* from outside.

## Hosted by your company

Here the application is not at the client any more. It runs in your network or your cloud account, and the clients only need a browser. All the work that the client had is now yours: updates, backup, alerts at night.
Your network is closed. Two doors are open: HTTPS for users, and a VPN for your administrators and for your own users who are not in the office. The networks of your clients are not in the picture, because nothing here reaches into them.

![Your network, closed except for two doors. Users from outside reach the reverse proxy on the application server over HTTPS 443, and your administrators come in through a VPN. Your own users in the office reach the same reverse proxy from inside. The application reaches the database server, the user store with the accounts of users from outside, your own Active Directory for your own users, the file storage and the logs. The mail service and the backup are outside of your network](diagrams/hosted-network.png)

**What is open, and what is locked:**

| From | To | Open? |
|---|---|---|
| The internet | Reverse proxy, 443 | Yes. Port 80 only leads to 443 |
| The internet | VPN | Yes, with a second factor |
| The internet | SSH, Remote Desktop, the port of the application, the database | **No** |
| Your office | Reverse proxy, 443 | Yes |
| VPN or jump server | SSH 22 or Remote Desktop 3389 of the application server | Yes, only from there |
| The application server | Database, user store, files, logs | Only the ports in the picture |
| Database, user store, files | Backup in another place | Yes, outgoing |
| The application server | Your own Active Directory | Yes, LDAPS 636 |
| The application server | Mail service | Yes, outgoing |
| Your network | Any network of a client | **No** |

- **Your own users** sign in with your Active Directory or LDAP, from the office or over the VPN.
- **Everybody else** gets an account in the user store of the application. You create it, and you can block it. This is a good approach for many applications, and [Sign-in](#sign-in) helps to decide for yours.
- **In a cloud account,** your Active Directory is usually not there, but in your office. Connect the two networks of your company with a VPN, and never open the directory to the internet. When your company has an
  [identity provider](#in-detail-when-your-company-has-an-identity-provider), that is often simpler.
- **It is the same application** as at a client. Only the settings are different. The certificate, the backup and the updates are now your work.
- **The backup belongs to another account.** Somebody who gets the password of your cloud account could otherwise delete the data and the backup together.

### When it grows: several servers in zones

![Users of all clients reach a load balancer in the entrance zone over HTTPS 443. Your own users reach it from inside. It passes the requests to two servers in the zone for applications. These reach the database, the user store, Redis and the file storage in the zone for data, and your own Active Directory. The monitoring asks from outside. Administrators come in through a VPN or a jump server. The backup is in another place, with another account](diagrams/hosted.png)

- **Three zones.** Only the entrance and the VPN have an address on the internet. Behind them are the applications, and then the data. Somebody who breaks into one zone still has a closed door
  in front of the next one. In a cloud, a zone is a subnet with its own rules.
- **S3 and Azure Blob are not in your subnet.** They have addresses on the internet. Switch public access off, and allow only your own network ("private endpoint").
- **A jump server** is the one server that administrators sign in to first. The others accept them only from there.
- **Start smaller.** One server with everything on it is fine for the first clients, and all [guides here](first-app.md) begin like that. Add the second server when an
  update must not be noticed: [Several servers](production/several-servers.md). On [Kubernetes](production/kubernetes.md), network rules draw the same borders.

### Keep the clients apart

This is the most important decision for a hosted application, and the most expensive one to change later.

![Three ways. An installation for each client: its own application and its own database. A database for each client: one application that knows the client from the sign-in. Everything together: one application and one database, with the client in each row](diagrams/clients-apart.png)

| | An installation for each | A database for each | Everything together |
|---|---|---|---|
| **A mistake in your code shows the data of another client** | Very unlikely | Only when it opens the wrong database | One forgotten filter is enough |
| **Restore the data of one client** | Easy | Easy | Hard: you have to pick rows out of a backup |
| **An update** | One for each client, at a time that suits them | One, and then the tables of each database | One |
| **Cost for one more client** | A whole installation | A database | Nearly nothing |
| **Good for** | A few large clients, strict rules | Companies as clients | Many small clients |

**When you are not sure,** begin with an installation for each client. It needs no special code, it is the same product that you deliver to a client on-premises, and with this toolkit one
more installation is one more folder with its own `service.conf`, or one more release of the [Helm chart](kubernetes.md). Give each one its own name, port, database and passwords. The
toolkit gives each one an account of its own, so that none can read the files of another. Do not set the same `ACCOUNT` for two of them.

**With everything together,** do not rely on a filter that each query has to remember. PostgreSQL and SQL Server can add it themselves (row-level security). Three traps:

- **In PostgreSQL, it does not count for the owner of the tables, nor for an administrator.** Nothing tells you. The application needs [the second account](#the-internal-database), which does not own the tables.
- **In PostgreSQL, a view goes around it.** A view uses the rights of its owner. Create it with `security_invoker = true`, which exists since version 15.
- **Connections are used again.** In PostgreSQL, set the client at the start of each transaction, and only for this transaction (`SET LOCAL`). In SQL Server, set it each time you open a connection. Otherwise the next user
  can have the client of the one before.

Write a test that signs in as client A and asks for something of client B, for every page.

**Where the client comes from:** the account in the user store says to which client somebody belongs. The address, such as `client-a.example.com`, or a field that the browser sends never decide which data somebody sees.

### When you need data of a client

**The client sends it, and you do not fetch it.** Somebody uploads a file in the application, or a program of the client calls the API of your application over HTTPS 443, with a key that only counts for this client.
You need no password, no VPN and no program in the network of the client.

When the data must not leave the client at all, the application belongs [to the client](#at-a-client-on-premises), and not into your network.

## Sign-in

Where the accounts are is a decision for each application. It depends on who uses it, and on what is there already. **A good approach for many** has two kinds of users, and each kind has its accounts in one place:

![Your own users are in the network in which the application runs, and their name and password go through the application to Active Directory or LDAP over LDAPS 636. Users from outside send name, password and a second factor, and the application compares them with the user store, a database of the application](diagrams/sign-in-stores.png)

| Who | Where the account is | Who creates and blocks it |
|---|---|---|
| **Users of the company that runs the application** | Its Active Directory or LDAP | Its IT, as for every other program. Somebody who leaves is blocked in one place |
| **Everybody else:** clients, partners | The user store, a database of your application | People of the company that runs the application, in the application |

"The company that runs the application" is the client on-premises, and you when you host it.

### Which way fits?

| Your application | Take |
|---|---|
| Only people of one company use it, and the company has a directory | Active Directory or LDAP alone. You need no user store, except for one account for emergencies |
| Only people from outside use it, such as a shop | The user store alone |
| Both use it | Both, as in the picture |
| A small tool, and no directory is there | The user store alone |
| The company already has an identity provider, or runs many applications | [The identity provider](#in-detail-when-your-company-has-an-identity-provider) for its own users |
| All computers are in one Windows domain, and nobody should type a password | [Windows Authentication](#your-own-users-without-a-form-windows-authentication) |
| Several of your applications have the same users from outside | One user store for all of them, as a database or a service of its own |

Make it a setting, so that the same application fits at a client and in your network. Write down what you have chosen and why.

**The words:** *Active Directory* is the directory of Microsoft for a Windows network, with all users, groups and computers. A *domain controller* is a server on which it runs. *LDAP* is the language in which programs ask a
directory, and Active Directory understands it. *Entra ID* (once Azure Active Directory) is something else: a service in the cloud, which speaks OpenID Connect and not LDAP.

### Your own users: Active Directory or LDAP

![Eight steps between browser, application and directory. The browser sends name and password. The application signs in to the directory with its own account, looks for the name and gets one entry with its groups. It then signs in as this entry with the password of the user. When that works, a group becomes a role, and the browser gets a cookie](diagrams/sign-in-directory.png)

- **Ask for:** the names of two domain controllers, the place in the directory where the users are (such as `DC=example,DC=com`), an account that can only read, and one group for each role in your application.
- **Always encrypted:** LDAPS on port 636, or StartTLS, which begins on port 389 and switches to encryption before the password is sent. Without it, passwords go through the network as readable text, and newer domain controllers refuse it. The certificate often comes from the authority of the company, so
  the server has to [trust it](production/company.md#5-certificates-from-your-own-authority). Never switch the check of the certificate off.
- **Only the directory of the network in which the application runs.** At a client, this is the one of the client, and the client sets it up. Hosted by you, it is your own. Never the other way around.
- **Only from inside.** The form for these accounts answers in the office and over the VPN, not on the internet. Give it an address of its own, such as `/signin/company`, and let the reverse proxy accept it
  only from your internal addresses. With a DMZ, the proxy there does not pass it on at all. With a load balancer, set the rule there: the servers behind it see only the address of the load balancer, which is an
  internal one, and would let everybody in.

### Users from outside: the user store

These accounts are yours, so their protection is your work too. Use the user management of your framework, such as ASP.NET Core Identity or the one of Django. Do not write it yourself.

- **No open registration** when you know your users. Somebody of the company that runs the application creates the account, and the user gets a link by mail that works once and only for some hours. There the user sets the password.
- **A password is never stored,** only its hash, with Argon2id, bcrypt or PBKDF2. Your framework does that. SHA-256 alone is not enough, because it is much too fast to guess.
- **A second factor,** such as a code from an app on the phone or a passkey. These accounts can be used from the whole internet.
- **Slow down guessing:** a limit for each name and for each address, in the application. A limit in the reverse proxy helps too, but the configurations in this toolkit do not set one. Many people in one office can share
  one address, so do not make that limit too small.
- **The same answer for a wrong name and a wrong password.** Otherwise anybody can find out who your clients are. The same counts for "I forgot my password".
- **Every account says to which client it belongs,** what it may do, and until when. Block an account that nobody has used for a long time, such as 90 days.
- **A new password has to end all open sessions** of this user, and so does blocking an account. Test both, because frameworks do not always do it at once. ASP.NET Core Identity, for example, looks only every
  30 minutes, unless you change that.
- **Write down** each sign-in, each failed one and each change of an account, without the password. This has names in it, so keep it apart from the log that is sent to others, and delete it after a fixed time.

**A separate database, or tables in the internal one?** Tables of their own are enough at the beginning. A database of its own, with its own account, is better when several applications share these users, or when the rest
of the application should not be able to read the hashes.

### Keep the two apart

- **The user chooses,** with two buttons such as "Company account" and "External account", or two addresses. The application asks only this one place. If it tried one after the other, passwords of users from outside
  would go to your Active Directory.
- **The same name can exist in both.** So the application remembers the place together with the number of the account, and never only the name or the mail address.
- **Users from outside get fewer rights.** When there is a directory, we recommend to give a role such as administrator only to accounts from it, except for the one in the next line. Without a directory, the administrators
  are in the user store too, each with a second factor.
- **One account for emergencies** in the user store, for the day on which the directory does not answer. It has a second factor, and the application accepts it only from inside. Its password is in a safe place, and each use of it sends an alert.

### In detail: when your company has an identity provider

It is a server for sign-ins that the company that runs the application has or rents, such as Entra ID, Keycloak or AD FS. The users of this company go there instead of typing their password into the application.
Hosted by you, it is never the one of a client.

![Nine steps between browser, application and identity provider. The browser opens a page and is sent to the provider. The user signs in there. The provider sends the browser back with a code. The application exchanges the code at the provider and gets a signed statement who it is. It checks the signature, creates a session and gives the browser a cookie](diagrams/sign-in-provider.png)

- **Ask for:** an entry for your application at the provider. You give the return address, such as `https://app.example.com/signin-oidc`, letter for letter. You get the address of the provider, a client id and
  a secret. The secret has an end date, so write it into [your calendar](production/company.md#11-the-calendar).
- **Ask also that the provider sends the groups or roles of the user.** Many do not do it by themselves, and then nobody gets in. Entra ID sends the ids of groups and not their names, and none at all
  for somebody in more than 200 groups. Roles that belong to your application ("app roles") avoid both.
- **Open in the firewall:** from the **browser** to the provider, and from the **server** to the provider, both 443. The provider does not call your application for a sign-in, so this also works for an application
  that is only in the internal network.
- **Use a library** that your framework recommends, with the "authorization code flow" and PKCE, a proof that the code is used by the same application that asked for it. Do not write the checks yourself.
- **Behind a reverse proxy,** the application has to know that users come over HTTPS. Otherwise it builds a return address with `http://`, and the provider refuses it. [Reverse proxy](reverse-proxy.md) has
  the headers for it.

### In detail: mistakes that let the wrong person in

| Mistake | What happens | Instead |
|---|---|---|
| An empty password goes to the directory | Many directories answer "signed in", because they take it for an anonymous visit | Refuse an empty password before you ask |
| The name goes into the search as it is | With `*` or `)(` in the name, somebody changes the search | Escape it with the function of your library |
| The search finds two entries, and you take the first | Somebody signs in as another person | Exactly one entry, otherwise refuse |
| You recognize a person by the mail address | An address can change, and can be given to somebody else | A number that stays: `objectGUID` in Active Directory, `iss` (which provider) together with `sub` (its number for this person) from an identity provider. In Entra ID, `sub` changes when your application gets a new entry there, `tid` with `oid` stays |
| Everybody who can sign in may come in | The whole company is in | Without a group that you know, there is no access |
| Groups inside of groups | `memberOf` shows only the direct ones, so somebody is missing | In Active Directory, search with the rule `1.2.840.113556.1.4.1941` |
| The session lives for weeks | Somebody who has left is still in | Some hours, then sign in again |
| You renew a session and ask only for the groups | A disabled account keeps its groups, so it stays in | Ask also whether the account is active. In Active Directory, the flag with the value 2 in `userAccountControl` means that it is disabled |
| Your form accepts any number of attempts | Somebody guesses passwords, or locks the Windows accounts of the whole company | Limit the attempts for each name and each address, below the limit of the directory |

### Your own users without a form: Windows Authentication

The browser proves who is signed in to Windows, and nobody types a password. It needs a domain, IIS and some features of Windows: [Windows Authentication](by-hand/iis.md#windows-authentication) has every step, with commands and with the mouse.

## The internal database

It can begin small and move later. Each step to the right costs more, and takes one risk away.

![Four stages. A file on the server. A database on the same server. A database on a server of its own. A database with a second copy that can take over](diagrams/database-stages.png)

| Stage | Good for | What you have to know |
|---|---|---|
| **1 A file** (SQLite) | One server, a tool for a team | It belongs on a disk of the server, never on a network share: it can be damaged there. Save it with the command of SQLite, not as a copy of the file while the application runs |
| **2 On the same server** | Most applications at the beginning | It listens on `127.0.0.1` only. Application and database share the memory |
| **3 On a server of its own** | Several servers with the application, or a client that already has a database server | The connection goes through the network now: encrypted, and the certificate is checked |
| **4 With a second copy** | When an hour without the application is expensive | The copy is **no backup**: a deleted row is deleted there a moment later. PostgreSQL does not switch by itself: that needs another program, or a database service that does it. The last changes can be missing, and the application has to find the new address. Try the switch before you need it |

**Everywhere the same:**

- **A database of its own, and an account of its own** for your application, which is no administrator.
- **Better two accounts for the database:** one that owns the tables and changes them during an update, and one for the daily work that cannot. With the data of several clients in one database, you need both.
- **A backup every night, in another place,** and once a quarter you bring it back on another server. [Backups](operations.md#backups).
- **Order of an update:** save, then change the tables, then start the new version. When the tables only get something added that the old version can leave empty, it still works with them, and you can
  [go back](operations.md#what-a-rollback-cannot-do).

**Moving from one stage to the next:** stop the application, save, restore in the new place, change the address in the settings, start. From 1 to 2 the kind of the database changes too, which is more work. Applications that
will have many users better begin with 2.

## Draw your own picture

1. Take the picture of [the parts](#the-parts). The [`.drawio` file](diagrams/infrastructure.drawio) opens in [draw.io](https://www.drawio.com), which is free.
2. Delete what you do not need, and write the names of your servers into the boxes.
3. Put a frame around each network.
4. Write a port on each arrow. Then [the list for the firewall](production/company.md#2-the-list-for-the-firewall) is nearly finished.

A picture with the names of real servers belongs into your own documentation, and not into a public repository.

## What this page does not do for you

The toolkit runs the application, and the reverse proxy in front of it. It does not set up Active Directory, an identity provider, a database cluster, a VPN or a load balancer of a cloud. No test here uses a real directory or
identity provider: these pictures show how the parts are usually connected, and the details of your provider are in its own documentation.
