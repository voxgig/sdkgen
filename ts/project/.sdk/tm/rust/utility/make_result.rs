use std::cell::RefCell;
use std::rc::Rc;

use crate::core::context::Context;
use crate::core::error::ProjectNameError;
use crate::core::helpers::setp;
use crate::core::result::SdkResult;
use crate::core::types::OutVal;
use crate::utility::voxgigstruct::Value;

pub fn make_result_util(
    ctx: &Rc<Context>,
) -> Result<Rc<RefCell<SdkResult>>, ProjectNameError> {
    if let Some(OutVal::Result(res)) = ctx.out_get("result") {
        return Ok(res);
    }

    let op = ctx.op.borrow().clone();
    let spec = ctx.spec.borrow().clone().ok_or_else(|| {
        ctx.make_error("result_no_spec", "Expected context spec property to be defined.")
    })?;
    let result = ctx.result.borrow().clone().ok_or_else(|| {
        ctx.make_error("result_no_result", "Expected context result property to be defined.")
    })?;

    spec.borrow_mut().step = "result".to_string();

    crate::utility::transform_response::transform_response_util(ctx);

    // `Value` has no slot for an entity, so the operation makes one of each
    // record that a list holds.
    if op.name == "list" && !matches!(result.borrow().resdata, Value::List(_)) {
        result.borrow_mut().resdata = Value::empty_list();
    }

    {
        let ctrl = ctx.ctrl.borrow().clone();
        let c = ctrl.borrow();
        if c.has_explain() {
            setp(&c.explain, "result", result.borrow().to_value());
        }
    }

    Ok(result)
}
