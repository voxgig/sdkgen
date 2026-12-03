// make_options over a config that declares a credential and its servers: a
// client without the credential is refused unless exempt, and a server is
// chosen by name.

use RUSTCRATE::core::helpers::{get_str, ja, jo};
use RUSTCRATE::{test_sdk, CtxSpec, ProjectNameError, Value};

fn config() -> Value {
    jo(vec![
        ("main", jo(vec![("name", Value::str("Probe"))])),
        ("options", jo(vec![
            ("base", Value::str("https://{region}.api.example.test")),
            ("server", jo(vec![("region", Value::str("eu"))])),
        ])),
        ("servers", ja(vec![
            jo(vec![
                ("name", Value::str("production")),
                ("url", Value::str("https://{region}.api.example.test")),
                ("variables", jo(vec![("region", Value::str("eu"))])),
            ]),
            jo(vec![
                ("name", Value::str("sandbox")),
                ("url", Value::str("https://sandbox.example.test")),
            ]),
        ])),
        ("credential", ja(vec![Value::str("apikey"), Value::str("secret")])),
    ])
}

fn construct(options: Value) -> Result<Value, ProjectNameError> {
    let client = test_sdk(Value::Noval, Value::Noval);
    let utility = client.get_utility();
    let ctx = utility.make_context(
        CtxSpec { options: Some(options), config: Some(config()), ..Default::default() },
        None,
    );
    *ctx.client.borrow_mut() = Some(client.clone());
    *ctx.utility.borrow_mut() = Some(utility.clone());
    utility.make_options(&ctx)
}

fn refused(options: Value, code: &str, words: &[&str]) {
    match construct(options) {
        Ok(_) => panic!("expected a {} error", code),
        Err(err) => {
            assert_eq!(err.code, code, "{}", err.msg);
            for word in words {
                assert!(err.msg.contains(word), "{}: {}", word, err.msg);
            }
        }
    }
}

fn active(on: bool) -> Value {
    jo(vec![("active", Value::Bool(on))])
}

#[test]
fn construction_refuses_a_client_with_no_credential() {
    refused(jo(vec![]), "auth_required", &["apikey and secret options", "\"auth\": Value::Null"]);
    refused(jo(vec![("apikey", Value::str("k1"))]), "auth_required", &["the secret option"]);
    refused(jo(vec![("apikey", Value::str("k1")), ("secret", Value::str(""))]),
        "auth_required", &["the secret option"]);
    refused(jo(vec![("feature", jo(vec![("secrets", active(false))]))]), "auth_required", &[]);
}

#[test]
fn construction_exemptions() {
    for options in [
        jo(vec![("apikey", Value::str("k1")), ("secret", Value::str("s1"))]),
        jo(vec![("auth", Value::Null)]),
        jo(vec![("test", active(true))]),
        jo(vec![("feature", jo(vec![("test", active(true))]))]),
        jo(vec![("feature", jo(vec![("secrets", active(true))]))]),
    ] {
        if let Err(err) = construct(options) {
            panic!("expected a client, got {}", err.msg);
        }
    }
}

#[test]
fn construction_names_a_server() {
    let base = |options: Vec<(&str, Value)>| -> String {
        let mut all = vec![("auth", Value::Null)];
        all.extend(options);
        get_str(&construct(jo(all)).expect("a client"), "base").unwrap_or_default()
    };
    assert_eq!(base(vec![("server", Value::str("sandbox"))]), "https://sandbox.example.test");
    assert_eq!(base(vec![("server", Value::str("production"))]), "https://eu.api.example.test");
    assert_eq!(
        base(vec![("server", Value::str("sandbox")), ("base", Value::str("http://localhost:9000"))]),
        "http://localhost:9000"
    );
    assert_eq!(base(vec![]), "https://eu.api.example.test");
    assert_eq!(
        base(vec![("server", jo(vec![("region", Value::str("us"))]))]),
        "https://us.api.example.test"
    );
    refused(jo(vec![("auth", Value::Null), ("server", Value::str("prod"))]),
        "server_unknown", &["'prod'", "production, sandbox"]);
    refused(jo(vec![("auth", Value::Null), ("server", Value::str("prod")), ("test", active(true))]),
        "server_unknown", &[]);
}
