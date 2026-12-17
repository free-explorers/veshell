//! The shell's requests about the password managers (see
//! `docs/specifications/password_managers.md`), each naming its provider.
//! None is answered with a secret but [`vault_reveal`], which the user asks
//! for to see one.

use serde::de::DeserializeOwned;
use serde::Deserialize;

use crate::backend::Backend;
use crate::flutter_engine::platform_channels::method_call::MethodCall;
use crate::state::State;
use crate::vault::contract::{EntryChange, Field, Operation, Secret, SignInStep};
use crate::vault::manager::{self, Reply, Settings};

#[derive(Deserialize)]
struct Vault {
    provider: String,
}

/// Routes a `vault_*` request.
pub fn vault<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    mut reply: Reply,
    data: &mut State<BackendData>,
) {
    match method_call.method() {
        "vault_configure" => vault_configure(method_call, reply, data),
        "vault_status" => vault_status(method_call, reply, data),
        "vault_unlock" => vault_unlock(method_call, reply, data),
        "vault_create" => vault_create(method_call, reply, data),
        "vault_sign_in" => vault_sign_in(method_call, reply, data),
        "vault_sign_out" => vault_sign_out(method_call, reply, data),
        "vault_forget" => vault_forget(method_call, reply, data),
        "vault_lock" => vault_lock(method_call, reply, data),
        "vault_sync" => vault_sync(method_call, reply, data),
        "vault_page_accounts" => vault_page_accounts(method_call, reply, data),
        "vault_search" => vault_search(method_call, reply, data),
        "vault_fill_page" => vault_fill_page(method_call, reply, data),
        "vault_window_accounts" => vault_window_accounts(method_call, reply, data),
        "vault_fill_window" => vault_fill_window(method_call, reply, data),
        "vault_entries" => vault_entries(method_call, reply, data),
        "vault_entry" => vault_entry(method_call, reply, data),
        "vault_save" => vault_save(method_call, reply, data),
        "vault_delete" => vault_delete(method_call, reply, data),
        "vault_copy" => vault_copy(method_call, reply, data),
        "vault_reveal" => vault_reveal(method_call, reply, data),
        method => reply.error(
            "method_not_found".to_owned(),
            format!("Method {method} not found"),
            None,
        ),
    }
}

/// Answers [method_call]'s arguments and its reply, or refuses it.
fn arguments<T: DeserializeOwned>(
    method_call: &MethodCall<serde_json::Value>,
    mut reply: Reply,
) -> Option<(T, Reply)> {
    let arguments = method_call
        .arguments()
        .and_then(|arguments| T::deserialize(arguments).ok());
    match arguments {
        Some(arguments) => Some((arguments, reply)),
        None => {
            reply.error(
                "invalid_arguments".to_owned(),
                format!("{}: unexpected arguments", method_call.method()),
                None,
            );
            None
        }
    }
}

/// `{providers, lockWithSession}`: the settings, sent as the shell starts and
/// as they change.
fn vault_configure<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    reply: Reply,
    data: &mut State<BackendData>,
) {
    if let Some((settings, mut reply)) = arguments::<Settings>(&method_call, reply) {
        manager::configure(data, settings);
        reply.success(None);
    }
}

/// `{provider}`: answers `{status, capabilities}`, starting the provider if
/// need be.
fn vault_status<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    reply: Reply,
    data: &mut State<BackendData>,
) {
    if let Some((Vault { provider }, reply)) = arguments(&method_call, reply) {
        manager::request(data, &provider, Operation::Status, reply);
    }
}

/// `{provider, password?}`: opens the vault; answers as [`vault_status`].
fn vault_unlock<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    reply: Reply,
    data: &mut State<BackendData>,
) {
    #[derive(Deserialize)]
    struct Payload {
        provider: String,
        #[serde(default)]
        password: Option<Secret>,
    }
    if let Some((Payload { provider, password }, reply)) = arguments(&method_call, reply) {
        manager::request(data, &provider, Operation::Unlock { password }, reply);
    }
}

/// `{provider, password}`: makes the vault, empty, opened with [password]
/// (a new KeePass file); answers as [`vault_status`].
fn vault_create<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    reply: Reply,
    data: &mut State<BackendData>,
) {
    #[derive(Deserialize)]
    struct Payload {
        provider: String,
        password: Secret,
    }
    if let Some((Payload { provider, password }, reply)) = arguments(&method_call, reply) {
        manager::request(data, &provider, Operation::Create { password }, reply);
    }
}

/// `{provider, server, email, password, step?}`: signs in to an account;
/// answers where it stands, `{next: done|second_step|email_sent|
/// new_device_code, status?, methods?}`. [step] is the contract's
/// (`{kind: send_email}`, `{kind: code, method, code}`,
/// `{kind: new_device_code, code}`).
fn vault_sign_in<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    reply: Reply,
    data: &mut State<BackendData>,
) {
    #[derive(Deserialize)]
    struct Payload {
        provider: String,
        server: String,
        email: String,
        password: Secret,
        #[serde(default)]
        step: Option<SignInStep>,
    }
    if let Some((payload, reply)) = arguments::<Payload>(&method_call, reply) {
        let operation = Operation::SignIn {
            server: payload.server,
            email: payload.email,
            password: payload.password,
            step: payload.step,
        };
        manager::request(data, &payload.provider, operation, reply);
    }
}

/// `{provider}`: forgets the account; answers as [`vault_status`].
fn vault_sign_out<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    reply: Reply,
    data: &mut State<BackendData>,
) {
    if let Some((Vault { provider }, reply)) = arguments(&method_call, reply) {
        manager::request(data, &provider, Operation::SignOut, reply);
    }
}

/// `{provider}`: forgets the profile the user removes, what its provider
/// kept deleted.
fn vault_forget<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    reply: Reply,
    data: &mut State<BackendData>,
) {
    if let Some((Vault { provider }, mut reply)) = arguments(&method_call, reply) {
        manager::forget(data, &provider);
        reply.success(None);
    }
}

/// `{provider}`: answers as [`vault_status`].
fn vault_lock<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    reply: Reply,
    data: &mut State<BackendData>,
) {
    if let Some((Vault { provider }, reply)) = arguments(&method_call, reply) {
        manager::request(data, &provider, Operation::Lock, reply);
    }
}

/// `{provider}`: synchronizes the open vault now; answers as
/// [`vault_status`].
fn vault_sync<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    reply: Reply,
    data: &mut State<BackendData>,
) {
    if let Some((Vault { provider }, reply)) = arguments(&method_call, reply) {
        manager::request(data, &provider, Operation::Sync, reply);
    }
}

/// `{provider, tileId, asked}`: the accounts of the login the tile's page
/// shows, `[{id, title, userName}]`; [asked] when the user did something for
/// it.
fn vault_page_accounts<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    reply: Reply,
    data: &mut State<BackendData>,
) {
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Payload {
        provider: String,
        tile_id: String,
        #[serde(default)]
        asked: bool,
    }
    if let Some((payload, reply)) = arguments::<Payload>(&method_call, reply) {
        manager::accounts_of_page(
            data,
            &payload.provider,
            &payload.tile_id,
            payload.asked,
            reply,
        );
    }
}

/// `{provider, text}`: the accounts matching a text, as
/// [`vault_page_accounts`].
fn vault_search<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    reply: Reply,
    data: &mut State<BackendData>,
) {
    #[derive(Deserialize)]
    struct Payload {
        provider: String,
        text: String,
    }
    if let Some((Payload { provider, text }, reply)) = arguments(&method_call, reply) {
        manager::request(data, &provider, Operation::Search { text }, reply);
    }
}

/// `{provider, account, tileId, origin, isCode}`: fills the login the tile's
/// page shows, if it is still on [origin], or the one-time code it asks.
fn vault_fill_page<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    reply: Reply,
    data: &mut State<BackendData>,
) {
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Payload {
        provider: String,
        account: String,
        tile_id: String,
        origin: String,
        #[serde(default)]
        is_code: bool,
    }
    if let Some((payload, reply)) = arguments::<Payload>(&method_call, reply) {
        manager::fill(
            data,
            &payload.provider,
            &payload.account,
            &payload.tile_id,
            &payload.origin,
            payload.is_code,
            reply,
        );
    }
}

/// `{provider, windowId, app, asked}`: the accounts of the application of a
/// window, [app] being `app://` and its desktop entry's id; as
/// [`vault_page_accounts`].
fn vault_window_accounts<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    reply: Reply,
    data: &mut State<BackendData>,
) {
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Payload {
        provider: String,
        window_id: String,
        app: String,
        #[serde(default)]
        asked: bool,
    }
    if let Some((payload, reply)) = arguments::<Payload>(&method_call, reply) {
        manager::accounts_of_window(
            data,
            &payload.provider,
            &payload.window_id,
            &payload.app,
            payload.asked,
            reply,
        );
    }
}

/// `{provider, account, windowId, app}`: types the login into the window as
/// key presses, once it has the keyboard; answers when they are all sent. A
/// Web page's window must still be on [app], the site its accounts were
/// listed for.
fn vault_fill_window<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    reply: Reply,
    data: &mut State<BackendData>,
) {
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Payload {
        provider: String,
        account: String,
        window_id: String,
        #[serde(default)]
        app: String,
    }
    if let Some((payload, reply)) = arguments::<Payload>(&method_call, reply) {
        manager::fill_window(
            data,
            &payload.provider,
            &payload.account,
            &payload.window_id,
            &payload.app,
            reply,
        );
    }
}

/// `{provider, text}`: the entries matching a text, as the manager's own
/// application lists them: `{accounts: [{id, title, userName, url}],
/// readOnly}`.
fn vault_entries<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    reply: Reply,
    data: &mut State<BackendData>,
) {
    #[derive(Deserialize)]
    struct Payload {
        provider: String,
        #[serde(default)]
        text: String,
    }
    if let Some((Payload { provider, text }, reply)) = arguments(&method_call, reply) {
        manager::request(data, &provider, Operation::Entries { text }, reply);
    }
}

#[derive(Deserialize)]
struct Account {
    provider: String,
    account: String,
}

/// `{provider, account}`: the entry, without its password: `{id, title,
/// userName, urls, notes, hasPassword}`.
fn vault_entry<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    reply: Reply,
    data: &mut State<BackendData>,
) {
    if let Some((Account { provider, account }, reply)) = arguments(&method_call, reply) {
        manager::request(data, &provider, Operation::Entry { account }, reply);
    }
}

/// `{provider, entry: {id?, title, userName, password?, urls, notes}}`:
/// saves an entry, a new one without [id], its password unchanged without
/// one; answers it as [`vault_entry`].
fn vault_save<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    reply: Reply,
    data: &mut State<BackendData>,
) {
    #[derive(Deserialize)]
    struct Payload {
        provider: String,
        entry: EntryChange,
    }
    if let Some((Payload { provider, entry }, reply)) = arguments(&method_call, reply) {
        manager::request(data, &provider, Operation::Save { entry }, reply);
    }
}

/// `{provider, account}`: deletes an entry (to the vault's trash, if it has
/// one); answers as [`vault_status`].
fn vault_delete<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    reply: Reply,
    data: &mut State<BackendData>,
) {
    if let Some((Account { provider, account }, reply)) = arguments(&method_call, reply) {
        manager::request(data, &provider, Operation::Delete { account }, reply);
    }
}

#[derive(Deserialize)]
struct AccountField {
    provider: String,
    account: String,
    field: Field,
}

/// `{provider, account, field: user_name|password}`: puts the field on the
/// clipboard, taken away after a while; the shell never sees it.
fn vault_copy<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    reply: Reply,
    data: &mut State<BackendData>,
) {
    if let Some((payload, reply)) = arguments::<AccountField>(&method_call, reply) {
        manager::copy(
            data,
            &payload.provider,
            &payload.account,
            payload.field,
            reply,
        );
    }
}

/// `{provider, account, field}`: the field itself, which the user asked to
/// see.
fn vault_reveal<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    reply: Reply,
    data: &mut State<BackendData>,
) {
    if let Some((payload, reply)) = arguments::<AccountField>(&method_call, reply) {
        manager::reveal(
            data,
            &payload.provider,
            &payload.account,
            payload.field,
            reply,
        );
    }
}
