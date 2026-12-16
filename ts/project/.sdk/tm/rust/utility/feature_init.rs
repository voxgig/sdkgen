use std::rc::Rc;

use crate::core::context::Context;
use crate::core::helpers::get_bool;
use crate::core::types::FeatureRef;
use crate::utility::option::feature_options;

pub fn feature_init_util(ctx: &Rc<Context>, f: &FeatureRef) {
    let fname = f.borrow().name();
    let fopts = feature_options(ctx, &fname);

    if get_bool(&fopts, "active") == Some(true) {
        f.borrow_mut().init(ctx, &fopts);
    }
}
