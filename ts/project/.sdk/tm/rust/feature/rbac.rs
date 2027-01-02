
use std::collections::HashMap;
use std::rc::Rc;

use crate::core::context::Context;
use crate::core::helpers::{get_str, setp};
use crate::core::types::{Feature, OutVal};
use crate::feature::support::*;
use crate::utility::op_key::{op_action, op_keys_of, ops_held};
use crate::utility::voxgigstruct::Value;

pub struct RbacFeature {
    pub name: String,
    pub active: bool,
    pub add_opts: Option<Value>,
    options: Value,
    granted: HashMap<String, bool>,

    // Activity tracking (mirrors the ts client._rbac record).
    pub allowed: i64,
    pub denied: i64,
    pub last: Value,
}

impl RbacFeature {
    pub fn new() -> RbacFeature {
        RbacFeature {
            name: "rbac".to_string(),
            active: true,
            add_opts: None,
            options: Value::Noval,
            granted: HashMap::new(),
            allowed: 0,
            denied: 0,
            last: Value::Noval,
        }
    }

    // What the rules ask of each operation, None for one that has no rule.
    fn required(&self, ctx: &Rc<Context>) -> Vec<Option<String>> {
        let rules = fopt_map(&self.options, "rules");
        let rule = |held| op_keys_of(ctx, held).iter().find_map(|key| get_str(&rules, key));
        ops_held(ctx).iter().map(rule).collect()
    }

    fn track(&mut self, ctx: &Rc<Context>, required: &str, allowed: bool) {
        if allowed {
            self.allowed += 1;
        } else {
            self.denied += 1;
        }
        let opname = ctx.op.borrow().name.clone();
        let last = Value::empty_map();
        setp(&last, "required", Value::str(required));
        setp(&last, "allowed", Value::Bool(allowed));
        setp(&last, "op", Value::str(opname));
        if let Some(action) = op_action(ctx) {
            setp(&last, "action", Value::str(action));
        }
        self.last = ctx.util().clean(ctx, &last);
    }

    fn reject(&mut self, ctx: &Rc<Context>, required: &str) {
        self.track(ctx, required, false);

        let opname = {
            let n = ctx.op.borrow().name.clone();
            let n = if n.is_empty() { "?".to_string() } else { n };
            match op_action(ctx) {
                Some(action) => format!("{}:{}", n, action),
                None => n,
            }
        };
        let err = ctx.make_error(
            "rbac_denied",
            &format!(
                "Permission \"{}\" required for operation \"{}\"",
                required, opname
            ),
        );

        // Short-circuit endpoint resolution; MakePoint surfaces this error
        // before any network activity.
        ctx.out_set("point", OutVal::Err(err));
    }
}

impl Feature for RbacFeature {
    fn name(&self) -> String {
        self.name.clone()
    }
    fn active(&self) -> bool {
        self.active
    }
    fn add_options(&self) -> Option<Value> {
        self.add_opts.clone()
    }

    fn init(&mut self, _ctx: &Rc<Context>, options: &Value) {
        self.options = options.clone();
        self.active = fopt_bool(options, "active", false);

        self.granted = HashMap::new();
        for p in fopt_str_list(options, "permissions").unwrap_or_default() {
            self.granted.insert(p, true);
        }
    }

    fn pre_point(&mut self, ctx: &Rc<Context>) {
        if !self.active {
            return;
        }

        let asked = self.required(ctx);
        if fopt_bool(&self.options, "deny", false) && asked.contains(&None) {
            return self.reject(ctx, "<default-deny>");
        }
        let required: Vec<String> = asked.into_iter().flatten().collect();
        let Some(first) = required.first() else {
            return;
        };

        let granted = |permission: &str| self.granted.get(permission).copied().unwrap_or(false);
        let missing = required.iter().find(|permission| !granted("*") && !granted(permission));
        match missing {
            Some(missing) => self.reject(ctx, missing),
            None => self.track(ctx, first, true),
        }
    }
}
