# Password managers

> Built (issue #391): the providers of Bitwarden, spoken natively, and of
> KeePass files, the vaults added from the settings, Web and the other
> applications. Next: remembering the account chosen for an application
> (issue #455). See the [steps](#steps).

## Description

Veshell uses the password manager the user already has (Bitwarden, KeePass)
to fill logins in [Web](browser.md) and in the other applications.
It tells when a login is available, and one shortcut opens the list of accounts
everywhere.

Veshell is not a password manager: the vault, its entries and their
synchronization belong to the manager. Its own application, or its web vault,
stays where entries are edited and organized.

Veshell speaks Bitwarden's protocol and KeePass's file format itself: nothing
else is installed for them. The user adds their vaults once, from the settings.

The shell, the compositor and Web know no manager by name. Each one is reached
through a **provider**, a small program speaking one contract.

## Split

| Concern | Owner |
| --- | --- |
| The vault, its entries, their synchronization | The password manager |
| Speaking to one manager, its keys, matching an address to accounts | Provider (its own process) |
| Starting the providers, the security rules, typing into applications | Compositor |
| Finding the login fields of a page and filling them | Web's helper process |
| Account list, badge, unlock dialog, the vaults' card, application associations | Shell |

```
Bitwarden server <-> provider --+                  +--> Web's helper: fills the fields
KeePass file     <-> provider --+--> compositor ---+
                                         |         +--> other applications: inserts text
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
| `fake` | A vault in memory, for the tests and the probe | Nothing |

| Operation | Answer | Required |
| --- | --- | --- |
| `status` | `not_installed`, `not_running`, `not_signed_in`, `locked` or `ready` | yes |
| `sign_in` | Signs in to an account: server, e-mail, master password, then the second step's code or the new device's when one is asked | no |
| `sign_out` | Forgets the account and the vault kept of it | no |
| `unlock` | Opens the vault: the manager asks by itself, or takes the master password | yes |
| `create` | Makes the vault, empty, opened with the master password given: a new KeePass file | no |
| `find(target)` | The accounts of a site or an application: id, title, user name | yes |
| `get(id, field)` | The user name, password or one-time code, as it is about to be used | yes |
| `search(text)` | The accounts matching a free text | no |
| `entries(text)` | Every entry matching a free text, as the manager's own application lists them (those `find` leaves out included), with their main address, and whether the vault is read only here | no (`edit`) |
| `entry(id)` | An entry without its password: title, user name, addresses, notes, whether it has a password | no (`edit`) |
| `save(entry)` | Writes an entry, a new one without an id, its password kept without one; answers it as `entry` | no (`edit`) |
| `delete(id)` | Deletes an entry, to the vault's trash if it has one | no (`edit`) |
| `sync` | Synchronizes the open vault with its manager now; answers the status once done | no |
| `lock`, `totp` | As the manager allows | no |

- A provider declares what it can do, and whether a `find` may make its
  manager ask the user something. The shell shows only what is possible.
- `find` and `search` never answer a secret. A provider whose manager returns
  passwords with its lists keeps them to itself.
- An account and an entry say whether they have a one-time code
  (`has_totp`). The provider computes it (`vault/totp.rs`, RFC 6238) when
  `get` asks for it; the secret it comes from never leaves the provider. An
  entry keeps it as an `otpauth://totp/…` address (KeePassXC's `otp`
  attribute, Bitwarden's `totp` field), a base32 secret alone (Bitwarden),
  or Steam's (`steam://…`, `encoder=steam`). To build: KeePassXC's former
  attributes (`TOTP Seed`), and writing a code to an entry.
- A target is an HTTPS origin (`https://example.org`; `http` for `localhost`
  only), or an application, `app://<application id>`. Any other is refused.
- Each vault the user added is a **profile** (an id the shell makes, a kind:
  `bitwarden`, `keepass`), read by a provider of its own: two Bitwarden
  accounts are two processes. The requests name the profile.
- Several vaults may be open; the list names each account's vault then.
- A provider handles secrets: only the profiles the user added are started,
  at their first use (`manager.rs`). A profile changed (another file) stops
  its provider; the next request starts one with the new settings. To build:
  another program, added by its path.
- A fake provider serves the tests and the probe's isolated instances.

## Adding a vault

Settings › Password managers › *Vaults* (`vault_profiles_editor.dart`) lists
the vaults the user added, one row each, with its kind and its state
(unlocked, locked, signed out, no database, not answering). Nothing is used
that the user did not add. A row opens on its settings, a page of its own: a
Bitwarden account's address and server, with *Sign out* (the sign-in form
once signed out); a KeePass file's database and key file, each chosen again
with the shell's file chooser; *Remove*, which stops the vault's provider
and deletes what it kept here (a Bitwarden account's vault and session),
even when it could not sign out, and leaves a KeePass file where it is.

*Add a password manager* opens the choice of a Bitwarden account or a
KeePass file, then that vault's step; the arrow at the top goes back a step.
Given up, or the settings closed, nothing is added; once added, the editor
is back on the vaults.

| Vault | Adding it |
| --- | --- |
| Bitwarden account | Signing in to it there ([Bitwarden](#bitwarden)): its server chosen in a list (bitwarden.com, bitwarden.eu, or a self-hosted one by its address) |
| KeePass file | *Open a file*: the database chosen with the shell's file chooser. *Create a file*: where (`~/Documents/Passwords.kdbx` first, if free, else chosen with the chooser), and its master password typed twice; the provider writes it ([KeePass](#keepass)) |

The profile of a Bitwarden account being signed in to, which its provider
needs, is not listed until it is signed in.

The vaults are shown the same wherever they are opened (`VaultBrowser`):
in the Helm, below a tab, over a window. Each vault is a row
(`VaultProfileItem`): its manager, its account or file below, and the Helm
rows' tonal button, a padlock while it is locked, else an arrow down. Choosing it opens the vault: what opens
it first (the master password, the sign-in form once a Bitwarden account is
signed out), then the vault browsed. Its row stays above it, its arrow
up, and choosing it again leads back to the vaults. Escape goes back too, then closes. Opened for a site or an
application (*Account list*), the logins a vault has for it are below its
row once it is open; nothing when it has none.

The Helm's *Passwords* card (`vault_control.dart`) is there once a vault is
added: the vaults' rows under its header, one vault as several. Choosing one
opens that row alone as a card of its own over the screen, on the vault, as
Volume's rows open (`ExpandableRow`), the rest of the card staying where it
is; closing the vault (its row, or Escape) closes it, and so does a click
outside.

A vault is browsed as the manager's own application shows it, step by step:

- Its entries, below a search that scrolls with them, each with its icon, its
  title, its user name and site. *Create a login* comes first, then the
  logins of the site or application it was opened for, highlighted, then
  the others. Without one (the Helm), a row opens the entry's page (an arrow
  at its end says so); with one, choosing a row fills it in, and an eye
  beside opens its page. Each row's *Copy* button opens a menu copying its
  user name, its password or its one-time code. The menu beside the search
  (⋮) offers *Synchronize*, when the manager can (Bitwarden: its server, at
  once; a KeePass file is read again by itself when it changes), and
  *Lock*, which leads back to what opens the vault.
- An entry's page: its user name, its password hidden, its sites and
  applications, shown as in the list below, and notes. The user name and the password are copied by the compositor
  ([Secrets](#secrets)); *Show password* gives the shell the password, at the
  user's request alone, for as long as the page is shown. *Edit*, and
  *Delete* once confirmed.
- An entry written: title (required), user name, password (left empty, it
  is kept), its sites and applications, notes. The sites and applications
  are a list (`vault_address_list.dart`): a site by its host, an application
  (`app://<id>`, its desktop file's) by its name and icon, any other address
  (`androidapp://…`) as written and kept; each taken out by its button. The
  field under them adds one: as it is typed, it offers the site it names
  (`https://` when typed without a scheme), then the installed applications
  matching it, searched as the launcher does; the arrows choose, Enter or a
  click adds. A bare word is no site; Enter refuses what matches nothing.
  One the entry has is not added twice. Generating a password fills the
  field at once and shows how, above it: its length (8 to 64, 20 first) and
  the kinds of characters (upper and lower case letters, digits, symbols, one
  at least), each change generating another. The characters are drawn by a
  secure random generator, each kind among them, those that look alike left
  out.

A vault written by its own application only (a KeePass file older than KDBX
4) is listed and read, never written: the list says so, without *Create a
login*, *Edit* or *Delete*. A vault that cannot be written lists the logins
of what it was opened for alone. The vaults are added, and their files or
accounts managed, in the settings.

A row is named by its account's e-mail address (kept in the profile once
signed in) or its file's name. Several accounts of Bitwarden, several files,
or both, may be added.

What is on the system only helps, without connecting to anything: the
chooser of the KeePass database opens on the one KeePassXC opened last
(`LastActiveDatabase` in `~/.cache/keepassxc/keepassxc.ini`), never used unless
chosen.

KeePassXC itself is not reached: its files are read as a KeePass file. What
its browser integration did beyond reading and writing entries is to build
here: hardware keys (challenge-response, which the `keepass` crate reads); its
one-time codes are read.

## Matching an address

`src/embedder/vault/matching.rs`, shared by the providers that read a vault
themselves (`bitwarden`, `keepass`).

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
  (`veshell/vaults/<profile>/bitwarden-device`). It gives the release of Bitwarden's
  clients of the `bitwarden-crypto` it uses (`Bitwarden-Client-Version`,
  required): the server serves the encryption that release reads, so the two
  move together.
- Bitwarden does not promise this interface to other clients. It changes
  slowly, its old clients having to go on working, but a new requirement
  (as the new device's verification was in 2025) stops signing in until
  Veshell follows.
- The account's file (`veshell/vaults/<profile>/bitwarden.json`, one
  directory per profile, which the compositor gives the provider in
  `VESHELL_BITWARDEN_DIRECTORY`; readable by the user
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
- Entries are written as Bitwarden's clients write them (`POST /ciphers`,
  `PUT /ciphers/<id>`, `PUT /ciphers/<id>/delete` to the account's trash),
  encrypted with the entry's own key before they leave, then the vault is
  synchronized at once. A change starts from the entry as the server last
  gave it: what Veshell does not write (passkeys, custom fields, its folder,
  how each address matches) is sent back as it was, and a changed password
  goes to the entry's history (the last five, as the clients keep). The
  server refuses a change made over another one (`lastKnownRevisionDate`):
  it fails, and the vault is read again. A new entry is the user's own, in
  no folder. Entries sealed whole, and those of a collection the account only
  reads, are not written (`read_only`).
- *Synchronize* (the list's menu) synchronizes at once, or waits for the
  synchronization under way, and lists the vault again.
- To build: the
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

- The database is the profile's (`database`), with its key file if it has one
  (`keyFile`), chosen in the settings with the shell's file chooser. The
  compositor gives them to the provider (`VESHELL_KEEPASS_DATABASE`,
  `VESHELL_KEEPASS_KEY_FILE`); another file stops the provider, the next
  request starting one with it. With the database gone the vault is *not
  signed in*, said *No KeePass database chosen*. A hardware key
  (challenge-response) is to build.
- It is opened with its master password, typed in the shell. A wrong password
  or key file is `wrong_password`; a file that cannot be read, `unavailable`.
- Its entries are written in KDBX 4 files; KDB and KDBX 3 files are read
  only (`read_only`), written by the user's KeePass application, which
  converts them. Before a write, the file is read again if it changed on
  disk, and never written over a change made elsewhere: the write goes to a
  file of the user's alone beside it, given the database's permissions, then
  renamed over it. A changed entry keeps its former version in its history
  and its fields referring to another entry; a new one goes to the root
  group, its addresses to the URL and the `KP2A_URL` fields. A deleted entry
  goes to the recycle bin (made if there is none), and is deleted for good
  from there or when recycling is off. Every entry outside the recycle bin is
  listed, those hidden from browsers included.
- A new database (`create`, from the card) is written once, empty, as KDBX 4,
  readable by the user alone:
  AES-256, Argon2id on 64 MiB (as KeePassXC's new databases; about half a
  second per opening), named after its file. It is never written over a file
  (`bad_request`, *A file is already there*); a write that fails leaves
  nothing behind. It is then open.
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
  second or two: the database's key derivation is meant to. The Argon2
  implementations are optimized in debug builds too (`Cargo.toml`).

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
| No account, or no usable vault | None |

The tab's menu still opens the accounts (*Fill the login*). There is no
*Never on this site*: a login page without an account shows nothing already.

### In Web

A script in a script world of its own (`browser/logins.rs`), apart from the one
that reads the page's metadata, finds the login fields, those added after the
load included. The badge is in the tile's tab; the page cannot see it.

A login is a visible password field with the text field before it, or the user
name's alone where the page says it is one (`autocomplete=username`), for the
sites asking for it first. Fields to choose a new password in are not one. A
field inside a web component is found once it has the focus.

Without either, a page asking a one-time code shows a login too, of another
kind (`loginIsCode`): a field the page says is one (`autocomplete=one-time-code`)
or names so (`otp`, `2fa`, `mfa`, `one-time` in its name or id). Its accounts
are those with a code: the badge counts them, the list shows them alone,
without *Create a login* nor the offer of adding the site, and the one chosen
fills the field with its code (`fillCode`). The compositor fills it as it does
a login, when the page still asks a code on the same site: the code goes from
the provider to the page, never to the shell. To build: a code split into a
field per digit.

A click in a login field (or Down in it) shows below it the way to the
logins below the tab (`BrowserFieldLogins`): *Fill the login*, with the
number of accounts for the site when the vaults can tell it without asking
the user. The shell draws it over the page, which sees nothing of it: the
script only says where the field is, in the page's pixels with the size of
its view, and the shell places it from that ratio, whatever the zoom.

- Only on the user's click or key (`isTrusted`): a page giving the focus to
  its field shows nothing.
- Only while a vault is open, or can be.
- The keyboard stays in the field. While it is shown, the script takes Down,
  Up, Escape, and Enter once it is selected, and gives them to the shell;
  the page does not see them. The other keys are the page's.
- It goes as the field loses the focus, is typed in, or leaves the view, as
  it is chosen, and with Escape.
- A field with suggestions of its own (`role=combobox`, `aria-autocomplete`,
  `aria-haspopup`, a `list`) keeps them: nothing is shown there, and it goes
  once the page expands its own (`aria-expanded`). The tab's key still opens
  the logins.

### In the other applications

Through `zwp_text_input_v3` (`src/embedder/text_input.rs`), with which a
client tells the compositor that the focused field is a password. The
compositor is the input method of every client that speaks it (smithay's
`set_compositor_input_method`): the clients still read the keyboard as
before, and the compositor may insert text into their field. A user's input
method (IBus, fcitx5) is relayed to them alongside (see `keyboard.md`), and
never reads a password field's keys nor the logins typed.

While the password field of a tile's window, or of its dialog, has the
keyboard (purpose `password` or `pin`), the tile's tab shows the key as
Web's does for a page: with the number of the application's accounts, or
alone while a vault is locked (asking the user nothing), and none without
an account. A click opens the accounts below the tab, or closes them, as
in Web; Super+P opens them there too (over the window's top when no tab is
shown). Unlike a page's, the key shows only while the field has the
keyboard: an application tells of no other. The
protocol gives where the field's cursor is to an input method client alone
(smithay keeps it), so nothing is placed next to the field. Veshell's
on-screen keyboard (#357) will need the protocol too.

| Client | Password field detected |
| --- | --- |
| GTK 3, GTK 4 (zenity), Qt 6 on Wayland | GTK 4 checked; the others expected: they speak the protocol |
| foot, other terminals | No: a terminal's field reads key presses (purpose `terminal`) |
| Chromium, Electron | To be tested |
| X11 | No |

The accessibility bus is not used: it would have to be turned on for every
application, and gives access to the whole content of their windows.

## Account list

The badge opens it, and so does the shortcut (`Super+P` by default,
`keyboard.hotkeys.system.fillLogin`), for the window or the page that has the
keyboard: for a page, below its tab as the address entry is; for another
application, over its window (to build: next to the field). The
application is the desktop file the window's id resolves to, `app://<id>`;
one without a desktop file has no account of its own, only the search. Not
for a window in gaming mode, nor the shell's own applications but Web.

The shortcut opens the list in Web even when the page shows no login its
script found: the accounts are those of the page's site, and the one chosen is
typed into the page's focused field as into another application's window
(`NativeApplication.loginSite`). The compositor lists them only for the site
the window's page is on, and types them only while it still is
(`page_changed` otherwise).

- It lists the vaults (`VaultBrowser`), one as several: below each open
  one, its accounts for the site or the application. The first of them comes
  selected, else the first row: a locked vault is opened from the keyboard
  at once. Choosing an account fills it; choosing a vault opens it, then
  browses it, its accounts for the site first, after *Create a login*, the
  others searched.
- The arrows select, Enter fills. To build: the user name or the password
  alone.
- An account's icon says what it is for, by its first address
  (`VaultAccountIcon`): an application's icon, a generic one while it is not
  installed; a site's once visited in Web (the icon Web keeps with the
  pages visited, on this machine: nothing is fetched for the list),
  else the default browser's; an account's for any other entry. The Helm's
  entries show it too.
- Each account has a *Copy* button opening a menu (`VaultCopyMenu`, as in
  the Helm): its user name, its password, its one-time code when it has one,
  copied without filling. The user copies the code once the page or the
  application asks for it. Filling does not copy it, since the site may not
  ask for it (a device it already knows), and the clipboard would be lost for
  nothing. The code goes from the provider to the clipboard through the
  compositor, as a copied password does, never to the shell. A page that
  asks for it is filled with it (see *In Web*).
- An entry's page (Helm, settings) has a row for its one-time code, copied
  the same way; it is not shown.
- A vault that can be written offers *Create a login*, first when it is
  browsed. The
  form (`VaultLoginForm`) asks a title (the site's host or the application's
  name), a user name and a password, which may be generated as in the Helm;
  *Save and fill* writes the entry with the site as its address, then fills
  it as if it had been chosen. A failed filling leaves the list, the new
  account in it.
- An account of another site, found by browsing the vault, offers
  once it filled the page to add the site to the entry: a notification below
  the tile's tab (*Add*, *Not now*), which waits for an answer. *Add* writes
  the entry with the site after its addresses, the rest kept as it is
  (`VaultNotices`); the site is then offered its account at once. Not for a
  private page, nor for a vault that cannot be written; a write refused (a
  vault read only here) comes back saying why. The same for an application,
  its `app://<id>` added.
- What a login says below a tab is one of the shell's own notifications
  (`SystemNotificationManager.showForTile`): in the tab's popups, as a
  client's notification is when its tile is out of view, kept in no history,
  one of each kind per tile.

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

- through `text-input` where the window's field with the keyboard speaks it
  (a terminal's excepted): the text is committed whole, whatever the
  keyboard layout. A password field gets the password alone; another field
  the user name, then Tab is pressed, and the password goes to the field
  Tab leads to (typed as key presses if none activates within a second).
  The window's field, inactive while the list had the keyboard, is waited
  for 200 ms once the window has it back;
- otherwise as key presses, with the user name, Tab, then the password. Enter
  is never pressed.

The insertion is bound to the window the list was opened for, and stops if the
focus leaves it. It never goes to the shell's own fields, the lock screen or a
polkit dialog.

The key presses (`vault_fill_window`) come from a keyboard source of their own
(`vault/typing.rs`):

- The window, or the dialog its tile's focus drives, gets the keyboard back
  from the list first; the presses wait for it, and for the keys that chose
  the account to be released, for a second at most.
- Each character is the key, and the Shift or AltGr held with it, that types
  it in the layout and the locks (Caps Lock) of the keyboard then; the keypad
  is never used. A character no key types (a dead key's, a control
  character) refuses the login before anything is pressed (`not_typeable`).
- They stop, releasing what they hold, if the window loses the keyboard
  (`focus_left`), if the user presses a key (`interrupted`) or if the session
  locks. The list then says the login may be typed in part.
- One login at a time (`busy`). The vault giving its user name only, it alone
  is typed, without Tab.

## Secrets

- A secret goes from the provider to the compositor, then to Web's helper,
  the focused client or the clipboard. It never reaches a log, a saved state
  or a crash report, nor the shell, but for the password of an entry's page
  the user asks to see (`vault_reveal`), kept nowhere.
- The providers clear the secrets they keep once done with them, as far as the
  libraries they go through allow, and their processes are not dumpable.
- A user name or a password the user copies (`vault_copy`) goes to the
  clipboard from the compositor, offered with `x-kde-passwordManagerHint`
  (`secret`), and is removed from it after 30 seconds if it is still there.

## Settings

`passwordManagers.profiles` (*Vaults*): the vaults added, managed from its
editor only (an id, a kind, a Bitwarden account's e-mail and server, a KeePass
file's database and key file). Settings › Password managers: *Lock with the
session* (`lockWithSession`). To build: the associated applications.

## Steps

1. The contract, the fake provider and KeePassXC (done; KeePassXC's provider
   was removed once KeePass files were read).
2. The compositor starting the providers, and Web: detection, badge, list and
   filling (done).
3. Matching the addresses (done).
4. Bitwarden spoken natively, signed in from the settings (done).
5. KeePass files (done), then the vaults as profiles added from the Helm's
   card (since from the settings), several of each kind, a new KeePass file made there (done); their
   entries listed, copied, shown, written and deleted there, with a password
   generator (done).
6. The shortcut and the list in the other applications, with key presses
   (done).
7. `text-input`: detection, the key in the tile's tab, insertion (done;
   nothing next to the field, whose place the compositor is not told).
8. One-time codes: copied, and filled where a page asks for one (done).

## Out of scope

- Saving a login typed into a page, once sent: a new login is created from
  the list first (*Create a login*), its password generated, then filled.

- Passkeys: WebKitGTK offers no WebAuthn, and password managers have no
  interface yet to provide them to the system.
- Creating a Bitwarden account, and its other kinds of entries (cards,
  identities, notes): its own application's.

## To be verified

- Bitwarden: signing in to a real account (the second steps, a new device's
  verification), against its servers and Vaultwarden; following the changes
  made on another device.
- KeePass: hardware keys (challenge-response).
- Which applications report their password fields.
