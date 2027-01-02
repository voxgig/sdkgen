// ProjectName SDK - the mock of test mode as the binary feature's plugins see
// it, and the far ends that they play in it. The mock itself knows no dialect.

import Foundation

protocol BinaryMock: AnyObject {
  // The records of an entity by id, which a far end may change.
  func records(_ entity: String) -> VMap

  // The parts of each upload, by a key of the far end's own: nil once it has ended.
  var parts: [String: [VMap?]?] { get set }

  func respond(_ ctx: Context, _ status: Int, _ data: Value, _ extra: VMap?) -> Value

  // Puts the links that a point hands out into a record, and gives those of its headers.
  func linked(_ ctx: Context, _ answer: Value) -> VMap

  // The file that a write carries, or nil where its form has none of that field.
  func sent(_ fetchdef: VMap, _ body: Data, _ field: String?) -> FarFile?

  // Makes bytes the file of a slot.
  func store(_ entity: String, _ id: Value, _ slot: String, _ data: Data)
}

struct FarFile {
  let data: Data
  let type: String
  let etag: String
}

// The far end of an upload session at a link.
protocol SessionFar {
  // Whether the dialect says completion itself.
  var signals: Bool { get }

  func asked(_ method: String, _ headers: [String: String]) -> FarAsked?

  func answer(_ held: FarHeld) -> FarAnswer
}

// What a request asks: a phase is `offset`, `append` or `abandon`.
struct FarAsked {
  let phase: String
  var offset: Int64 = 0
}

// A session as it stands when its far end answers. `record` is what one that is
// complete answers with.
struct FarHeld {
  let phase: String
  let offset: Int64
  let size: Int64?
  let complete: Bool
  let expires: String?
  let record: Value
}

struct FarAnswer {
  let status: Int
  var headers: VMap? = nil
  var json: Value = .noval
}

// The far end of uploads in parts.
protocol PartsFar {
  // Nil where the call is none of an upload's.
  func answer(_ mock: BinaryMock, _ ctx: Context, _ fetchdef: VMap, _ body: Data?) -> FarTold?

  // A create made a record.
  func opened(_ mock: BinaryMock, _ ctx: Context, _ record: VMap)

  // The headers that answer the bytes of a part at its link: nil where they are of none.
  func takes(_ mock: BinaryMock, _ ctx: Context, _ sent: FarFile) -> VMap?
}

// An answer. Nil in it asks for the request's body first.
struct FarTold {
  let answer: Value?
}

// What a call is to the upload in parts that makes it, which the mock of test
// mode reads, whether its request went out, and what it was answered.
final class Heard {
  var of: HeardOf? = nil
  var sent = false
  var status = -1
  var record: Value = .noval
  var headers: Value = .noval
}

// The upload's record, and which of how many parts the call is for.
struct HeardOf: CustomStringConvertible, CustomReflectable {
  let entity: String
  let key: Value
  let role: String
  var index = 0
  var count: Int64 = 0

  // The key is a secret of the client's.
  var description: String { "HeardOf[" + entity + ", " + role + "]" }
  var customMirror: Mirror { Mirror(self, children: [:]) }
}
