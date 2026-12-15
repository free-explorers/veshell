//! The shell's requests about the password managers (see
//! `docs/specifications/password_managers.md`), each naming its provider.
//! None is answered with a secret.

use serde::de::DeserializeOwned;
use serde::Deserialize;

use crate::backend::Backend;
use crate::flutter_engine::platform_channels::method_call::MethodCall;
use crate::state::State;
use crate::vault::contract::{Operation, Secret, SignInStep};
use crate::vault::manager::{self, Reply, Settings};

#[derive(Deserialize)]
struct Vault {
    provider: String,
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
pub fn vault_configure<BackendData: Backend + 'static>(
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
pub fn vault_status<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    reply: Reply,
    data: &mut State<BackendData>,
) {
    if let Some((Vault { provider }, reply)) = arguments(&method_call, reply) {
        manager::request(data, &provider, Operation::Status, reply);
    }
}

/// `{provider, password?}`: opens the vault; answers as [`vault_status`].
pub fn vault_unlock<BackendData: Backend + 'static>(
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

/// `{provider, server, email, password, step?}`: signs in to an account;
/// answers where it stands, `{next: done|second_step|email_sent|
/// new_device_code, status?, methods?}`. [step] is the contract's
/// (`{kind: send_email}`, `{kind: code, method, code}`,
/// `{kind: new_device_code, code}`).
pub fn vault_sign_in<BackendData: Backend + 'static>(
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
pub fn vault_sign_out<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    reply: Reply,
    data: &mut State<BackendData>,
) {
    if let Some((Vault { provider }, reply)) = arguments(&method_call, reply) {
        manager::request(data, &provider, Operation::SignOut, reply);
    }
}

/// `{provider}`: answers as [`vault_status`].
pub fn vault_lock<BackendData: Backend + 'static>(
    method_call: MethodCall<serde_json::Value>,
    reply: Reply,
    data: &mut State<BackendData>,
) {
    if let Some((Vault { provider }, reply)) = arguments(&method_call, reply) {
        manager::request(data, &provider, Operation::Lock, reply);
    }
}

/// `{provider, tileId, asked}`: the accounts of the login the tile's page
/// shows, `[{id, title, userName}]`; [asked] when the user did something for
/// it.
pub fn vault_page_accounts<BackendData: Backend + 'static>(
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
pub fn vault_search<BackendData: Backend + 'static>(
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

/// `{provider, account, tileId, origin}`: fills the login the tile's page
/// shows, if it is still on [origin].
pub fn vault_fill_page<BackendData: Backend + 'static>(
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
    }
    if let Some((payload, reply)) = arguments::<Payload>(&method_call, reply) {
        manager::fill(
            data,
            &payload.provider,
            &payload.account,
            &payload.tile_id,
            &payload.origin,
            reply,
        );
    }
}
