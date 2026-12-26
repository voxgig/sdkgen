// ProjectName SDK - an entity's named bytes (mirrors
// utility/codec/HandleCodec.ts). Each call is one run of the entity's own
// operation on the slot's point.

#pragma once

#include <cstdint>
#include <optional>
#include <string>
#include <vector>

#include "../../core/types.hpp"

namespace sdk {

// The bytes come back as std::vector<uint8_t>: a byte type no caller can
// take for text, while sources take a std::string or the same vector.
class BinaryHandle {
public:
  BinaryHandle(SdkEntityPtr entity, const std::optional<std::string>& slot)
      : entity_(std::move(entity)), slot_(slot.value_or("")) {
    for (const auto& def : entity_->binarySlots()) {
      if (def.name == slot_) def_ = def;
    }
  }

  const std::string& name() const { return slot_; }

  // The whole body, or one range of it, within limit.buffer. With the binary
  // feature active every call is the feature's.
  std::vector<uint8_t> bytes(const Value& opts = Value::undef(),
                             const Value& ctrl = Value::undef()) {
    const BinarySlotDef& def = direction(true);
    if (BinaryApi* api = feature()) return api->bytes(call(def, true), opts, ctrl);
    if (!is_nullish(getp(opts, "range"))) throw inactive("read a range");
    Value transfer = vmap({ { "slot", Value(slot_) }, { "direction", Value("read") } });
    if ("load" == def.read) entity_->load(select(def), withTransfer(ctrl, transfer));
    Value got = getp(transfer, "bytes");
    if (!got.is_string()) return {};
    return std::vector<uint8_t>(got.as_string().begin(), got.as_string().end());
  }

  // Sends the source as the slot's body; resolves to the entity.
  SdkEntityPtr put(BinarySource source, const Value& opts = Value::undef(),
                   const Value& ctrl = Value::undef()) {
    const BinarySlotDef& def = direction(false);
    if (BinaryApi* api = feature()) return api->put(call(def, false), std::move(source), opts, ctrl);
    Value transfer = vmap({ { "slot", Value(slot_) }, { "direction", Value("write") } });
    BinarySources body{ { "$body", std::move(source) } };
    Value run = withTransfer(ctrl, transfer);
    if ("update" == def.write) entity_->updateWith(select(def), std::move(body), run);
    else if ("patch" == def.write) entity_->patchWith(select(def), std::move(body), run);
    else entity_->createWith(select(def), std::move(body), run);
    return entity_;
  }

  // The body as it arrives (stream plugin); open() is the same reader.
  BinaryReadStreamPtr stream(const Value& opts = Value::undef(), const Value& ctrl = Value::undef()) {
    return need("stream")->stream(call(direction(true), true), opts, ctrl);
  }

  BinaryReadStreamPtr open(const Value& opts = Value::undef(), const Value& ctrl = Value::undef()) {
    return need("open")->stream(call(direction(true), true), opts, ctrl);
  }

  // The body handed to sink a chunk at a time (stream plugin).
  SdkEntityPtr pipe(std::function<void(const std::string&)> sink, const Value& opts = Value::undef(),
                    const Value& ctrl = Value::undef()) {
    return need("pipe")->pipe(call(direction(true), true), std::move(sink), opts, ctrl);
  }

  // The body written to the caller's path, or under the server's name made
  // safe inside dir (fs plugin).
  SdkEntityPtr save(const std::string& path, const Value& opts = Value::undef(),
                    const Value& ctrl = Value::undef()) {
    return need("save")->save(call(direction(true), true), path, opts, ctrl);
  }

  // A save that continues the partial a token names, from its offset
  // (resume plugin). save() takes the same token as opts `resume`, in its
  // value form.
  SdkEntityPtr saveResume(const std::string& path, const BinaryResumeToken& token,
                          const Value& opts = Value::undef(), const Value& ctrl = Value::undef()) {
    BinaryApi* api = need("save");
    return api->saveResume(call(direction(true), true), path, token, opts, ctrl);
  }

  SdkEntityPtr saveInto(const std::string& dir, const Value& opts = Value::undef(),
                        const Value& ctrl = Value::undef()) {
    return need("saveInto")->saveInto(call(direction(true), true), dir, opts, ctrl);
  }

  // The last completed transfer of this slot; a slot the entity does not
  // have is binary_slot_unknown.
  std::optional<BinaryInfo> info() {
    if (!def_) {
      throw error("binary_slot_unknown", "Entity \"" + entity_->getName() +
        "\" has no binary slot \"" + slot_ + "\".");
    }
    BinaryApi* api = feature();
    return nullptr == api ? std::nullopt : api->info(entity_.get(), slot_);
  }

  // The resume token of this slot's last kept partial, if any.
  std::optional<BinaryResumeToken> token() {
    if (!def_) {
      throw error("binary_slot_unknown", "Entity \"" + entity_->getName() +
        "\" has no binary slot \"" + slot_ + "\".");
    }
    BinaryApi* api = feature();
    return nullptr == api ? std::nullopt : api->token(entity_.get(), slot_);
  }

private:
  SdkEntityPtr entity_;
  std::string slot_;
  std::optional<BinarySlotDef> def_;

  BinaryApi* feature() {
    SdkClient* client = entity_->sdkClient();
    return nullptr == client ? nullptr : client->binary.get();
  }

  BinaryApi* need(const std::string& what) {
    BinaryApi* api = feature();
    if (nullptr == api) throw inactive(what);
    return api;
  }

  BinaryCall call(const BinarySlotDef& def, bool read) {
    return { entity_, slot_, read ? def.read : def.write, select(def), read ? "read" : "write" };
  }

  static Value select(const BinarySlotDef& def) {
    return def.action.empty() ? vmap() : vmap({ { "$action", Value(def.action) } });
  }

  // A copy of the caller's ctrl with the transfer: the caller's map gains no key.
  static Value withTransfer(const Value& ctrl, const Value& transfer) {
    Value out = vmap();
    if (ctrl.is_map()) {
      for (const auto& kv : *ctrl.as_map()) map_put(out, kv.first, kv.second);
    }
    map_put(out, "transfer", transfer);
    return out;
  }

  const BinarySlotDef& direction(bool read) {
    std::string entity = entity_->getName();
    if (!def_) {
      throw error("binary_slot_unknown", "Entity \"" + entity + "\" has no binary slot \"" +
        slot_ + "\".");
    }
    if ((read ? def_->read : def_->write).empty()) {
      throw error("binary_slot_direction", "The binary slot \"" + slot_ + "\" of entity \"" +
        entity + "\" cannot be " + (read ? "read" : "written") + ".");
    }
    return *def_;
  }

  SdkErrorPtr inactive(const std::string& what) {
    return error("binary_feature_inactive", "The binary slot \"" + slot_ + "\" of entity \"" +
      entity_->getName() + "\" cannot " + what +
      " without the binary feature; in core it answers bytes() and put().");
  }

  static SdkErrorPtr error(const std::string& code, const std::string& msg) {
    return std::make_shared<SdkError>(code, msg, nullptr);
  }
};

// A handle on any entity, for code that knows none by its class.
inline BinaryHandle binaryHandle(SdkEntityPtr entity,
                                 const std::optional<std::string>& slot = std::nullopt) {
  return BinaryHandle(std::move(entity), slot);
}

}  // namespace sdk
