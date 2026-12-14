# Password managers

> Tracked in issue #391. Built so far: the [contract](#provider-contract) and
> its providers (`src/embedder/vault/`), which the compositor does not start yet.

## Description

Veshell uses the password manager the user already has (KeePassXC, Bitwarden)
to fill logins in [Web](browser.md) and in the other applications. It tells
when a login is available, and one shortcut opens the list of accounts
everywhere.

Veshell is not a password manager: the vault, its entries and their
synchronization belong to the manager. Its own application stays where entries
are edited and organized.

The shell, the compositor and Web know no manager by name. Each one is reached
through a **provider**, a small program speaking one contract.

## Split

| Concern | Owner |
| --- | --- |
| The vault, its entries, matching an address to accounts | The password manager |
| Speaking to one manager, its session key | Provider (its own process) |
| Starting the providers, the security rules, typing into applications | Compositor |
| Finding the login fields of a page and filling them | Web's helper process |
| Account list, badge, unlock dialog, settings, application associations | Shell |

```
KeePassXC <-> provider --+                  +--> Web's helper: fills the fields
                         +--> compositor ---+
Bitwarden <-> provider --+        |         +--> other applications: inserts text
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

Veshell's own providers are `veshell vault-provider NAME`: `keepassxc`,
`bitwarden` and `fake`.

| Operation | Answer | Required |
| --- | --- | --- |
| `status` | `not_installed`, `not_running`, `not_signed_in`, `locked` or `ready` | yes |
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
- A provider handles secrets: only the ones the user turned on in the settings
  are started. KeePassXC and Bitwarden ship with Veshell. Another program can
  be added by its path.
- A fake provider serves the tests and the probe's isolated instances.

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

Through `bw serve`, of Bitwarden's official command line client, run on an
inherited socket (`--hostname fd+connected://<fd>`) rather than on its default
port, which any local program could query. It works with Bitwarden's servers
and self-hosted ones; `bw` requires HTTPS. The user signs in once with
`bw login`.

- It matches the addresses, `app://` ones included, and has a free search.
- Unlocking gives a session key. The provider keeps it in memory, stops `bw`
  when idle (it holds about 200 MB) and starts it again with the key (about a
  third of a second): the master password is asked once per session. `bw` only
  takes the key from its environment, which the user's other programs can read
  while it runs: this does not protect from a malicious program of the same
  user.
- The vault is synchronized when it is unlocked and as `bw` stops, when nobody
  waits for it.
- An entry that asks for the master password again gives only its user name.
- To build: to tell that a login is available without starting `bw`, the provider keeps
  in memory the titles, user names and addresses of the vault, without
  secrets. This only decides whether to show the badge: the accounts offered
  are always the ones `bw` matches.

`rbw`, an unofficial client, was considered and set aside: its last change is
a year old, and it fails to create entries on current Vaultwarden servers.

## Locking

- The vault is unlocked once per session, at its first use.
- While the session is locked, the compositor refuses every request but
  `status` and `lock`. The vault itself stays open, so unlocking the session is
  enough to use it again.
- *Lock the vault with the session* (off by default) locks it too, and drops
  the session key. Without it, the key stays in memory through the lock screen
  and suspend.
- A vault is never opened by surprise: the master password is asked only after
  the user acts on the badge, the list or the shortcut.

Bitwarden's master password is typed in a shell dialog, as the session's is on
the lock screen, and goes to the provider. It is never saved nor logged.

## Telling that a login is available

A badge shows that an account is available. It takes neither the focus nor the
keyboard, and nothing is ever filled before the user acts.

| State | Badge |
| --- | --- |
| Accounts found | A key, with their number |
| Vault locked, or a provider whose `find` may ask something | A neutral key |
| No account, no vault, or *Never here* | None |

*Never here* is kept by site or application, and undone in the settings. None is
kept from a private page.

### In Web

A script in a script world of its own, apart from the one that reads the
page's metadata, finds the login fields, those added after the load included.
The badge is in the tile's tab; the page cannot see it.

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

The shortcut (`Super+P` by default) or the
badge opens it: for a page, below its tab as the address entry is; for another
application, next to the field, or over the window.

- The accounts of the site or application come first, then the search.
- Enter fills the selected account. Other actions give the user name, the
  password or the one-time code alone.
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
  with their origin shown.
- The script has no request to read a password: it only receives the one
  chosen.
- The authentication a server asks for (HTTP Basic, Digest) offers the
  accounts of its origin.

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

Settings › Password managers: the providers with their state, *Lock the vault
with the session*, whether to show the badge, the associated applications, and
the sites and applications set to *Never here*.

## Steps

1. The contract, the fake provider, KeePassXC and Bitwarden (done).
2. The compositor starting the providers, and Web: detection, badge, list and filling.
3. The shortcut and the list in the other applications, with key presses.
4. `text-input`: detection, badge next to the field, insertion.
5. One-time codes, then saving and generating passwords.

## Out of scope

- Passkeys: WebKitGTK offers no WebAuthn, and password managers have no
  interface yet to provide them to the system.
- Creating a vault, and editing its entries.

## To be verified

- KeePassXC: its association and access dialogs, and unlocking on demand.
- Bitwarden: its own servers, two-step login, and following the changes made
  on another device.
- Which applications report their password fields.
