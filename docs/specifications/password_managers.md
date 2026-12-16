# Password managers

> Tracked in issue #391. Built so far: the providers of KeePassXC, of
> Bitwarden, spoken natively, and of KeePass files, and Web. Next: the
> shortcut and the list in the other applications. See the [steps](#steps).

## Description

Veshell uses the password manager the user already has (Bitwarden, KeePass,
KeePassXC) to fill logins in [Web](browser.md) and in the other applications.
It tells when a login is available, and one shortcut opens the list of accounts
everywhere.

Veshell is not a password manager: the vault, its entries and their
synchronization belong to the manager. Its own application, or its web vault,
stays where entries are edited and organized.

Veshell speaks Bitwarden's protocol and KeePass's file format itself: nothing
else is installed for them. The user adds their manager once in the settings.

The shell, the compositor and Web know no manager by name. Each one is reached
through a **provider**, a small program speaking one contract.

## Split

| Concern | Owner |
| --- | --- |
| The vault, its entries, their synchronization | The password manager |
| Speaking to one manager, its keys, matching an address to accounts | Provider (its own process) |
| Starting the providers, the security rules, typing into applications | Compositor |
| Finding the login fields of a page and filling them | Web's helper process |
| Account list, badge, unlock dialog, settings, application associations | Shell |

```
Bitwarden server <-> provider --+                  +--> Web's helper: fills the fields
KeePass file     <-> provider --+--> compositor ---+
KeePassXC        <-> provider --+        |         +--> other applications: inserts text
                                         |
                                         +--> shell: titles and user names only
```

## Provider contract

A provider is a process the compositor starts. It reads requests on its
standard input and writes messages on its standard output, one JSON object per
line (`contract.rs`), and ends when its input closes. It opens no port. A
provider that crashes leaves the session alone; its vault shows as unavailable.

Its first message is `hello`, with the contract's version and what it can do.
Each request has an `id`, which its answer repeats; requests are answered in
order. A `status` message tells that the vault changed by itself.

```
< {"type":"hello","version":1,"capabilities":{"unlock":"password","search":true,...}}
> {"id":1,"op":"find","target":"https://example.org"}
< {"type":"answer","id":1,"ok":{"accounts":[{"id":"1","title":"Example","user_name":"alice"}]}}
> {"id":2,"op":"get","account":"1","field":"password"}
< {"type":"answer","id":2,"ok":{"secret":"..."}}
```

Veshell's own providers are `veshell vault-provider NAME`:

| Provider | Reaches | Installed for it |
| --- | --- | --- |
| `bitwarden` | Bitwarden's servers and self-hosted ones, spoken to natively | Nothing |
| `keepass` | A KeePass database file (`.kdbx`) | Nothing |
| `keepassxc` | KeePassXC while it runs, through its browser integration | KeePassXC |
| `fake` | A vault in memory, for the tests and the probe | Nothing |

| Operation | Answer | Required |
| --- | --- | --- |
| `status` | `not_installed`, `not_running`, `not_signed_in`, `locked` or `ready` | yes |
| `sign_in` | Signs in to an account: server, e-mail, master password, then the second step's code or the new device's when one is asked | no |
| `sign_out` | Forgets the account and the vault kept of it | no |
| `unlock` | Opens the vault: the manager asks by itself, or takes the master password | yes |
| `find(target)` | The accounts of a site or an application: id, title, user name | yes |
| `get(id, field)` | The user name, password or one-time code, as it is about to be used | yes |
| `search(text)` | The accounts matching a free text | no |
| `lock`, `totp`, `save`, `generate` | As the manager allows | no |

- A provider declares what it can do, and whether a `find` may make its
  manager ask the user something. The shell shows only what is possible.
- `find` and `search` never answer a secret. A provider whose manager returns
  passwords with its lists keeps them to itself.
- A target is an HTTPS origin (`https://example.org`; `http` for `localhost`
  only), or an application, `app://<application id>`. Any other is refused.
- Several providers may be active; the list names each account's vault then.
- A provider handles secrets: only the ones the user added in the settings
  are started, at their first use (`manager.rs`). To build: another program,
  added by its path.
- A fake provider serves the tests and the probe's isolated instances.

## Adding a manager

The user adds their manager in the settings, once: nothing is used that they
did not add.

| Manager | Adding it |
| --- | --- |
| Bitwarden | Signing in to the account ([Bitwarden](#bitwarden)) |
| KeePass | Picking the database file, and its key file if it has one |
| KeePassXC | Turning it on; KeePassXC asks to accept Veshell at the first use |

What is on the system only helps, without connecting to anything: the
chooser of the KeePass database opens on the one KeePassXC opened last
(`LastActiveDatabase` in `~/.cache/keepassxc/keepassxc.ini`), never used unless
chosen; KeePassXC running without its browser integration is told how to turn
it on (to build).

## Matching an address

`src/embedder/vault/matching.rs`, shared by the providers that read a vault
themselves (`bitwarden`, `keepass`). KeePassXC matches by itself.

- An address's registrable domain comes from the public suffix list, its
  private part included (`gist.github.com` is of `github.com`, `example.co.uk`
  is not of `co.uk`, `user.github.io` is its own).
- Each manager's rules are followed as it states them, so that an entry
  matches the same sites as in its own clients:
  - Bitwarden (`LoginUriView.matchesUri`): by base domain, host, start, exact
    address, regular expression or never, per address; the account's
    default; its equivalent domains; `script.google.com` not reached by
    `google.com`. A unicode name and its punycode are one.
  - KeePass, as KeePassXC reads it (`BrowserService::handleURL`): the entry's
    URL, any of its subdomains; its additional URLs (`KP2A_URL…`), where `*`
    is a wildcard and quotes ask for the exact address; a port named; the
    scheme (an entry without one is `https`, as KeePassXC's default); `www.`
    left out when its group asks. The best matches are listed first
    (`sortPriority`).
- The tests take the cases of Bitwarden's and KeePassXC's own matching tests.
- A target is an origin, never a page's path: the rules comparing whole
  addresses (start, exact, regular expression, quotes, a wildcard's path)
  see the origin's root page, `https://example.org/`. An entry for a deeper
  page is found by a search instead. Such entries are rare; the contract
  would carry the path if they were not.
- Where Veshell is stricter: an address of another scheme
  (`androidapp://…`) has no domain or host, so it matches no site; a
  wildcard host alone (`https://*`) matches nothing; regular expressions are
  Rust's (linear time), one their syntax refuses matches nothing.
- An application (`app://<id>`) matches an address that is the same,
  ignoring the case.

## KeePassXC

Through the protocol of its browser extension (a local socket, encrypted
messages). KeePassXC must be running with its browser integration on, and asks
the user to accept the association once. The association is saved in the
user's data (`veshell/vaults/keepassxc.json`), readable by this user alone.

- It matches the addresses, `app://` ones included, and signals when the
  database locks and unlocks.
- The protocol has no free search. KeePassXC offers one only as the
  session's Secret Service, which another keyring usually owns: `search` is
  declared only when KeePassXC owns it (to build). Otherwise the list searches by
  the address typed.
- A `find` may make KeePassXC ask for access to an entry: it is only sent once
  the user opens the list. The passwords it answers are kept in the provider
  for a minute, until the database locks or until the next `find`: reading them
  again could make KeePassXC ask a second time.
- `unlock` makes KeePassXC show its window; a `status` message follows.
- When the vault locks is KeePassXC's own setting.

## Bitwarden

Spoken to natively (`src/embedder/vault/bitwarden/`): Veshell signs in to
the account and reads the vault itself. Nothing is installed: Node and `bw`
are not needed.

- The network is Veshell's: the few requests of Bitwarden's own clients
  (prelogin, the identity server's tokens, their refresh, the vault's
  synchronization, the e-mail of a second step), as their code makes them.
  They are the same for Bitwarden's servers and self-hosted ones, Vaultwarden
  included.
- The cryptography is Bitwarden's, `bitwarden-crypto` (GPL 3.0 or
  Bitwarden's license; Veshell takes the GPL), from crates.io: the master
  key, the user key it wraps, the private key, the organizations' keys,
  each entry's own key, and the entries sealed whole (Bitwarden's "blob"
  entries) as well as field by field. Its new versions bring Bitwarden's new
  kinds of keys.
- The rest of Bitwarden's SDK is not used: its sign in names every device a
  Chrome browser of one identifier shared by all, and takes neither a new
  device's verification nor, in its newer form, a second step. Its other
  crates are not published current.
- The user signs in from the settings: server (bitwarden.com, bitwarden.eu or
  self-hosted, in HTTPS), e-mail, master password, then the second step's
  code (an authenticator's, an e-mail's, a YubiKey's; Duo and security keys
  are not taken) or the code of a new device's verification, sent by e-mail.
- The server only takes the clients it knows: Veshell signs in as a desktop
  client (`desktop`, a Linux desktop), on a device of its own named Veshell,
  whose identifier stays from one sign in to the next
  (`veshell/vaults/bitwarden-device`). It gives the release of Bitwarden's
  clients of the `bitwarden-crypto` it uses (`Bitwarden-Client-Version`,
  required): the server serves the encryption that release reads, so the two
  move together.
- Bitwarden does not promise this interface to other clients. It changes
  slowly, its old clients having to go on working, but a new requirement
  (as the new device's verification was in 2025) stops signing in until
  Veshell follows.
- The account's file (`veshell/vaults/bitwarden.json`, readable by the user
  alone) keeps, as Bitwarden's own clients do, the vault as the server gives
  it, encrypted, to open fast and offline; with the key derivation, the user
  key wrapped by the master key, and the session's refresh token encrypted by
  the user key. Nothing in it is usable without the master password.
- The user key lives in the provider's memory while unlocked, in Bitwarden's
  key store, never in an environment or a file; so does the access token.
- The vault is synchronized aside at unlocking, then every five minutes while
  unlocked. A session ended on the server (signed out of all devices, the
  device removed) signs out here too.
- Addresses are matched by Veshell ([Matching an address](#matching-an-address)),
  with the account's equivalent domains and Bitwarden's it did not exclude,
  each address by its own way, else by base domain.
- Deleted and archived entries are not offered. An entry that asks for the
  master password again gives only its user name.
- To build: one-time codes; synchronizing on demand from the list; the
  organizations of a provider (a managed service's); a key derivation
  changed on another device.

Set aside:

- Bitwarden's command line client, `bw serve`, the first provider: about
  200 MB of Node while it runs, to install separately, and a session key only
  taken from its environment, which the user's other programs can read.
- `rbw`, an unofficial client: its last change is a year old, and it fails to
  create entries on current Vaultwarden servers. Its forks (`rbw-ng` among
  them) are weeks old and kept by one person each.

## KeePass

A KeePass database file, read with the `keepass` crate (KDB, KDBX 3 and 4;
MIT), without KeePassXC running (`src/embedder/vault/keepass_file.rs`).

- The database is the one the user picks in the settings
  (`passwordManagers.keepass.database`), with its key file if it has one
  (`keyFile`), through the shell's file chooser. The compositor gives them to
  the provider (`VESHELL_KEEPASS_DATABASE`, `VESHELL_KEEPASS_KEY_FILE`); another
  file stops the provider, the next request starting one with it. Without a
  database (or with one gone) the vault is *not signed in*, said *No KeePass
  database chosen*. A hardware key (challenge-response) is to be verified.
- It is opened with its master password, typed in the shell. A wrong password
  or key file is `wrong_password`; a file that cannot be read, `unavailable`.
- Read only: the entries are written by the user's KeePass application.
  Saving (step 8) goes through KeePassXC, or waits for writing to be sure.
- The logins are KeePassXC's browser integration's: neither in the recycle
  bin, nor in a group hiding its entries from browsers (`BrowserHideEntries`,
  inherited by the subgroups unless they say otherwise), nor hidden themselves
  (`BrowserHideEntry`). Their addresses are the URL and the `KP2A_URL` fields,
  matched with the group's `BrowserOmitWww`; a field referring to another
  entry's (`{REF:P@I:…}`) is read from it. An entry without any address is
  only searched. The `keepass` crate reads a custom data value that is valid
  base64 (`true`) as binary: it is encoded back.
- The file is checked every 2 seconds while unlocked, and read again with the
  same key when it changed on disk (a synchronization, KeePassXC saving it);
  the vault locks if it no longer opens with it, and is *not signed in* once
  the file is gone.
- Its key lives in the provider's memory while unlocked; a password is read
  from the database when asked for, not kept in the list. Opening takes a
  second or two: the database's key derivation is meant to.

## Locking

- The vault is unlocked once per session, at its first use.
- While the session is locked, the compositor refuses every request but
  `status` and `lock`. The vault itself stays open, so unlocking the session is
  enough to use it again.
- *Lock with the session* (off by default) locks it too, and drops
  the session key. Without it, the key stays in memory through the lock screen
  and suspend.
- A vault is never opened by surprise: the master password is asked only after
  the user acts on the badge, the list or the shortcut.

A master password Veshell asks for (Bitwarden, KeePass) is typed in the shell,
as the session's is on the lock screen, and goes to the provider. It is never
saved nor logged.

## Telling that a login is available

A badge shows that an account is available. It takes neither the focus nor the
keyboard, and nothing is ever filled before the user acts.

| State | Badge |
| --- | --- |
| Accounts found | A key, with their number |
| Vault locked, or a provider whose `find` may ask something | A neutral key |
| No account, no usable vault, or *Never on this site* | None |

*Never on this site* is kept by site or application, and undone in the
settings. It is not offered on a private page. The tab's menu still opens the
accounts (*Fill the login*).

### In Web

A script in a script world of its own (`browser/logins.rs`), apart from the one
that reads the page's metadata, finds the login fields, those added after the
load included. The badge is in the tile's tab; the page cannot see it.

A login is a visible password field with the text field before it, or the user
name's alone where the page says it is one (`autocomplete=username`), for the
sites asking for it first. Fields to choose a new password in are not one. A
field inside a web component is found once it has the focus.

A click in a login field (or Down in it) shows the site's accounts below the
field, as browsers show their suggestions (`BrowserFieldLogins`). The shell
draws them over the page, which sees nothing of them: the script only says
where the field is, in the page's pixels with the size of its view, and the
shell places them from that ratio, whatever the zoom.

- Only on the user's click or key (`isTrusted`): a page giving the focus to
  its field shows nothing.
- The keyboard stays in the field. While the accounts are shown, the script
  takes Down, Up, Escape, and Enter once one is selected, and gives them to
  the shell; the page does not see them. The other keys are the page's.
- They go as the field loses the focus, is typed in, or leaves the view, as
  one is chosen, and with Escape.
- A field with suggestions of its own (`role=combobox`, `aria-autocomplete`,
  `aria-haspopup`, a `list`) keeps them: the accounts are not shown there, and
  they go once the page expands its own (`aria-expanded`). The tab's key
  still opens them.
- Only the accounts a vault gives without asking its user are listed. A
  locked vault, or a manager that may ask (KeePassXC), offers *Fill the login*
  instead, which opens the accounts below the tab.
- Not on a site set to *Never on this site*.

### In the other applications

Through `zwp_text_input_v3`, with which a client tells the compositor that the
focused field is a password, and where its cursor is. The badge is placed next
to the field. Veshell does not implement the protocol yet; it is also what the
on-screen keyboard (#357) needs.

| Client | Password field detected |
| --- | --- |
| GTK 3, GTK 4, Qt 6 on Wayland | Expected: they speak the protocol |
| Chromium, Electron | To be tested |
| X11 | No |

With no such signal, a window whose application has an account shows the badge
in its tab as it opens, without claiming that a field is there. The
accessibility bus is not used: it would have to be turned on for every
application, and gives access to the whole content of their windows.

## Account list

The badge opens it, and later the shortcut (`Super+P` by default): for a page, below its tab as the address entry is; for another
application, next to the field, or over the window.

- The accounts of the site or application come first, then the search.
- A locked vault is opened there.
- The arrows select, Enter fills. To build: the user name, the password or the
  one-time code alone.
- An account chosen by search for an application is remembered: the shell
  keeps the application's id with the account's id and provider, no secret.
  Veshell writes nothing in the vault for it, but reads the `app://` addresses
  the user added there.

## Filling

### A page

The helper fills the fields, without submitting the form.

- Values are typed arguments of the script (`call_async_javascript_function`),
  never part of its source.
- The origin is WebKit's, not what the page says. It is checked again right
  before filling: a navigation in between cancels it.
- HTTPS only, and `localhost`.
- The page's main frame only, at first. Frames of another origin come later,
  with their origin shown. Nor the windows a page opens (`window.open`) yet.
- The script has no request to read a password: it only receives the one
  chosen.
- To build: the authentication a server asks for (HTTP Basic, Digest) offers
  the accounts of its origin.

Once filled, a password can be read by the page, as in any browser.

### Another application

The compositor inserts the text itself, so no portal is involved:

- through `text-input` where the client has a focused field: the text is
  committed whole, whatever the keyboard layout;
- otherwise as key presses, with the user name, Tab, then the password. Enter
  is never pressed.

The insertion is bound to the window the list was opened for, and stops if the
focus leaves it. It never goes to the shell's own fields, the lock screen or a
polkit dialog.

## Secrets

- A secret goes from the provider to the compositor, then to Web's helper or
  the focused client. It never reaches the shell, a log, a saved state or a
  crash report.
- The providers clear the secrets they keep once done with them, as far as the
  libraries they go through allow, and their processes are not dumpable.
- A password the user copies is offered with `x-kde-passwordManagerHint`, and
  removed from the clipboard after a delay if it is still there.

## Settings

Settings › Password managers (`passwordManagers`): the managers added, with
their state (`providers`); Bitwarden's sign in and KeePass's database and key
file (`keepass.database`, `keepass.keyFile`);
whether to show the badge (`showBadge`), *Lock with the session*
(`lockWithSession`), and the sites set to *Never on this site*
(`ignoredSites`). To build: the associated applications.

## Steps

1. The contract, the fake provider and KeePassXC (done).
2. The compositor starting the providers, and Web: detection, badge, list and
   filling (done).
3. Matching the addresses (done).
4. Bitwarden spoken natively, signed in from the settings (done).
5. KeePass files (done).
6. The shortcut and the list in the other applications, with key presses.
7. `text-input`: detection, badge next to the field, insertion.
8. One-time codes, then saving and generating passwords.

## Out of scope

- Passkeys: WebKitGTK offers no WebAuthn, and password managers have no
  interface yet to provide them to the system.
- Creating a vault, and editing its entries.

## To be verified

- KeePassXC: its association and access dialogs, and unlocking on demand.
- Bitwarden: signing in to a real account (the second steps, a new device's
  verification), against its servers and Vaultwarden; following the changes
  made on another device.
- KeePass: hardware keys (challenge-response).
- Which applications report their password fields.
