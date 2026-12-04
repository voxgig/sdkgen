/-
Compatibility and migration for a generated SDK, stated abstractly.

Core Lean 4 only (no Mathlib), toolchain leanprover/lean4:v4.24.1, the one
aontu's own definition under `spec/` uses.  Check it with:

    lean Compat.lean

It prints the axioms each headline theorem rests on; none of them is `sorryAx`.

The sections follow §4 of ../compatibility-and-migration.md:

  1. Schemas, and the three modes of a compatibility gate
  2. Variance: the exact condition for a drop-in replacement
  3. Shims: compatibility up to an adapter, and why shims chain
  4. What no shim can do
  5. Data migrations, round trips and the complement
  6. Deliberate breaks and deprecation
  7. The entity catalogue as a naming of wire operations
  8. A three-valued gate
-/

namespace Compat

/-! ## 1. Schemas and the modes of a gate -/

/-- A schema is the set of instances it admits. -/
def Schema (α : Type) := α → Prop

/-- `backward`: the new schema admits every instance the old one admitted.
    A reader built for `new` reads everything written under `old`. -/
def Backward {α : Type} (old new : Schema α) : Prop := ∀ x, old x → new x

/-- `forward`: the old schema admits every instance the new one admits.
    A reader built for `old` reads everything written under `new`. -/
def Forward {α : Type} (old new : Schema α) : Prop := ∀ x, new x → old x

/-- `full`: both. -/
def Full {α : Type} (old new : Schema α) : Prop := Backward old new ∧ Forward old new

theorem Backward.refl {α : Type} (s : Schema α) : Backward s s := fun _ h => h

/-- Compatible steps chain: a history of backward-compatible releases is
    backward compatible end to end. -/
theorem Backward.trans {α : Type} {a b c : Schema α}
    (h₁ : Backward a b) (h₂ : Backward b c) : Backward a c :=
  fun x hx => h₂ x (h₁ x hx)

theorem Forward.trans {α : Type} {a b c : Schema α}
    (h₁ : Forward a b) (h₂ : Forward b c) : Forward a c :=
  fun x hx => h₁ x (h₂ x hx)

/-- An upgrade is backward compatible exactly when the matching rollback is
    forward compatible.  One relation, read in two directions. -/
theorem backward_iff_forward_swap {α : Type} (old new : Schema α) :
    Backward old new ↔ Forward new old := Iff.rfl

/-- NO FREE LUNCH.  Under plain set semantics, a change that is compatible in
    both directions admits exactly the same instances: it is no change at all.
    Every useful evolution therefore gives up one direction, or brings extra
    structure (a default, a must-ignore rule, a shim). -/
theorem full_iff_same {α : Type} (old new : Schema α) :
    Full old new ↔ ∀ x, old x ↔ new x :=
  ⟨fun h x => ⟨h.1 x, h.2 x⟩, fun h => ⟨fun x => (h x).1, fun x => (h x).2⟩⟩


/-! ## 2. Variance -/

/-- An operation, as a client sees it: what it accepts and what it may return. -/
structure Op (ι ο : Type) where
  accepts : Schema ι
  returns : Schema ο

/-- A client of an operation: what it may send and what it can handle. -/
structure Client (ι ο : Type) where
  sends : Schema ι
  handles : Schema ο

/-- The client and the operation work together. -/
def Safe {ι ο : Type} (c : Client ι ο) (op : Op ι ο) : Prop :=
  (∀ i, c.sends i → op.accepts i) ∧ (∀ o, op.returns o → c.handles o)

/-- The variance rule: accept at least as much, return at most as much.
    Requests are gated `backward`, responses are gated `forward`. -/
def Replaces {ι ο : Type} (new old : Op ι ο) : Prop :=
  Backward old.accepts new.accepts ∧ Forward old.returns new.returns

/-- The rule is sufficient: every client that worked still works. -/
theorem replaces_sound {ι ο : Type} {new old : Op ι ο} (h : Replaces new old) :
    ∀ c : Client ι ο, Safe c old → Safe c new :=
  fun _ hc => ⟨fun i hi => h.1 i (hc.1 i hi), fun o ho => hc.2 o (h.2 o ho)⟩

/-- The rule is necessary: if it fails, some client that worked now breaks.
    The witness is the tightest client of the old operation. -/
theorem replaces_complete {ι ο : Type} {new old : Op ι ο}
    (h : ∀ c : Client ι ο, Safe c old → Safe c new) : Replaces new old :=
  h ⟨old.accepts, old.returns⟩ ⟨fun _ hi => hi, fun _ ho => ho⟩

/-- So the variance rule is EXACTLY drop-in replaceability. -/
theorem replaces_iff {ι ο : Type} (new old : Op ι ο) :
    Replaces new old ↔ ∀ c : Client ι ο, Safe c old → Safe c new :=
  ⟨replaces_sound, replaces_complete⟩

/-- MUST-IGNORE.  A reader that looks at an answer only through a projection
    `π` (it ignores what it does not know) tolerates every change that is
    invisible through `π`.  That is strictly more than the variance rule
    admits: the new operation may return answers the old one never did, so
    long as they look like old answers once the unknown part is ignored. -/
theorem must_ignore {ι ο κ : Type} (π : ο → κ) (c : Client ι ο) (old new : Op ι ο)
    (blind : ∀ o o', π o = π o' → (c.handles o ↔ c.handles o'))
    (hin : Backward old.accepts new.accepts)
    (hout : ∀ o, new.returns o → ∃ o', old.returns o' ∧ π o = π o')
    (h : Safe c old) : Safe c new :=
  ⟨fun i hi => hin i (h.1 i hi),
   fun o ho =>
     let ⟨o', ho', e⟩ := hout o ho
     (blind o o' e).2 (h.2 o' ho')⟩


/-! ## 3. Shims -/

/-- A surface: its requests and, for each request, the type of its answers.
    The public API of one SDK version is a surface; so is one version of the
    remote API. -/
structure Surface where
  Req : Type
  Res : Req → Type

/-- An implementation answers every request.  `F` carries the effects (the
    network, failure, state); the theorems hold for any lawful functor. -/
def Impl (F : Type → Type) (S : Surface) := (q : S.Req) → F (S.Res q)

/-- A shim presents the surface `Old` on top of the surface `New`: it turns
    each old request into a new one, and each new answer back into an old one. -/
structure Shim (Old New : Surface) where
  req : Old.Req → New.Req
  res : (q : Old.Req) → New.Res (req q) → Old.Res q

namespace Shim

/-- Run a new implementation behind a shim: the result implements `Old`. -/
def run {F : Type → Type} [Functor F] {Old New : Surface}
    (s : Shim Old New) (impl : Impl F New) : Impl F Old :=
  fun q => s.res q <$> impl (s.req q)

/-- The identity shim: no change. -/
def id (S : Surface) : Shim S S := ⟨fun q => q, fun _ r => r⟩

/-- Shims compose: old-on-middle and middle-on-new give old-on-new. -/
def comp {A B C : Surface} (s : Shim A B) (t : Shim B C) : Shim A C :=
  ⟨fun q => t.req (s.req q), fun q r => s.res q (t.res (s.req q) r)⟩

theorem run_id {F : Type → Type} [Functor F] [LawfulFunctor F] {S : Surface}
    (impl : Impl F S) : (Shim.id S).run impl = impl := by
  funext q
  simp [run, Shim.id]

theorem run_comp {F : Type → Type} [Functor F] [LawfulFunctor F] {A B C : Surface}
    (s : Shim A B) (t : Shim B C) (impl : Impl F C) :
    (s.comp t).run impl = s.run (t.run impl) := by
  funext q
  simp [run, comp, Functor.map_map]

end Shim

/-- `new`, seen through `s`, behaves exactly as `old` did. -/
def Preserves {F : Type → Type} [Functor F] {Old New : Surface}
    (s : Shim Old New) (old : Impl F Old) (new : Impl F New) : Prop :=
  s.run new = old

/-- SHIMS CHAIN.  If every step of a history has a preserving shim, so does the
    whole history: compatibility-up-to-shim is transitive, so a chain of
    per-release shims carries the oldest surface forward indefinitely. -/
theorem Preserves.comp {F : Type → Type} [Functor F] [LawfulFunctor F]
    {A B C : Surface} {s : Shim A B} {t : Shim B C}
    {a : Impl F A} {b : Impl F B} {c : Impl F C}
    (h₁ : Preserves s a b) (h₂ : Preserves t b c) : Preserves (s.comp t) a c := by
  unfold Preserves at *
  rw [Shim.run_comp, h₂, h₁]

theorem Preserves.id {F : Type → Type} [Functor F] [LawfulFunctor F]
    {S : Surface} (a : Impl F S) : Preserves (Shim.id S) a a :=
  Shim.run_id a


/-! ## 4. What no shim can do -/

/-- An implementation that reads a world: the remote service's state, or
    anything else the surface observes. -/
def WImpl (W : Type) (S : Surface) := (q : S.Req) → W → S.Res q

/-- Run a world-reading implementation behind a shim. -/
def Shim.runW {W : Type} {Old New : Surface}
    (s : Shim Old New) (impl : WImpl W New) : WImpl W Old :=
  fun q w => s.res q (impl (s.req q) w)

/-- A SHIM CANNOT RESTORE WHAT THE NEW SURFACE NO LONGER OBSERVES.  If two
    worlds look the same through every new request, but some old request told
    them apart, then no shim presents the old behaviour on the new surface.
    This is the precise sense in which a removal is a real break. -/
theorem no_shim_of_lost_observation {W : Type} {Old New : Surface}
    (old : WImpl W Old) (new : WImpl W New) (w₁ w₂ : W)
    (same : ∀ q', new q' w₁ = new q' w₂)
    (q : Old.Req) (differ : old q w₁ ≠ old q w₂) :
    ¬ ∃ s : Shim Old New, ∀ q w, s.runW new q w = old q w := by
  intro ⟨s, hs⟩
  apply differ
  rw [← hs q w₁, ← hs q w₂]
  simp [Shim.runW, same]

/-- Conversely a shim always exists when the old behaviour factors through the
    new one, and the factorisation IS the shim. -/
theorem shim_of_factorisation {W : Type} {Old New : Surface}
    (old : WImpl W Old) (new : WImpl W New)
    (f : Old.Req → New.Req) (g : (q : Old.Req) → New.Res (f q) → Old.Res q)
    (h : ∀ q w, g q (new (f q) w) = old q w) :
    ∃ s : Shim Old New, ∀ q w, s.runW new q w = old q w :=
  ⟨⟨f, g⟩, h⟩


/-! ## 5. Data migrations, round trips and the complement -/

/-- A migration between an old record shape `A` and a new one `B`. -/
structure Migration (A B : Type) where
  up : A → B
  down : B → A

namespace Migration

/-- Old data survives a trip through the new shape. -/
def UpDown {A B : Type} (m : Migration A B) : Prop := ∀ a, m.down (m.up a) = a

/-- New data survives a trip through the old shape. -/
def DownUp {A B : Type} (m : Migration A B) : Prop := ∀ b, m.up (m.down b) = b

/-- Lossless in both directions: the two shapes are the same information. -/
def Lossless {A B : Type} (m : Migration A B) : Prop := m.UpDown ∧ m.DownUp

def comp {A B C : Type} (m : Migration A B) (n : Migration B C) : Migration A C :=
  ⟨fun a => n.up (m.up a), fun c => m.down (n.down c)⟩

/-- Lossless migrations chain.  A RENAME is the canonical lossless migration:
    any pair of mutually inverse maps qualifies, by definition. -/
theorem Lossless.comp {A B C : Type} {m : Migration A B} {n : Migration B C}
    (hm : m.Lossless) (hn : n.Lossless) : (m.comp n).Lossless :=
  ⟨fun a => by simp [Migration.comp, hn.1 (m.up a), hm.1 a],
   fun c => by simp [Migration.comp, hm.2 (n.down c), hn.2 c]⟩

/-- If going down forgets a distinction, nothing can bring it back. -/
theorem not_downUp_of_forgetful {A B : Type} (m : Migration A B)
    (b₁ b₂ : B) (hne : b₁ ≠ b₂) (hsame : m.down b₁ = m.down b₂) : ¬ m.DownUp := by
  intro h
  apply hne
  rw [← h b₁, ← h b₂, hsame]

end Migration

/-- The additive change: the new shape is the old one plus a field of type `C`,
    filled with a default on the way up and dropped on the way down. -/
def addField {A : Type} (C : Type) (c₀ : C) : Migration A (A × C) :=
  ⟨fun a => (a, c₀), fun b => b.1⟩

/-- Old data round-trips: an additive change with a default is backward
    compatible for data. -/
theorem addField_upDown {A C : Type} (c₀ : C) : (addField (A := A) C c₀).UpDown :=
  fun _ => rfl

/-- New data does NOT round-trip: a client that reads the record in the old
    shape and writes it back resets the new field to its default. -/
theorem addField_not_downUp {A C : Type} (c₀ c : C) (a : A) (h : c ≠ c₀) :
    ¬ (addField (A := A) C c₀).DownUp :=
  Migration.not_downUp_of_forgetful _ (a, c) (a, c₀)
    (fun e => h (congrArg Prod.snd e)) rfl

/-- The repair: carry what the old shape cannot hold (the COMPLEMENT) beside it.
    `split` and `merge` are mutually inverse. -/
structure Complemented (A B C : Type) where
  split : B → A × C
  merge : A × C → B
  merge_split : ∀ b, merge (split b) = b
  split_merge : ∀ p, split (merge p) = p

namespace Complemented

/-- An old client edits the part it understands; the rest rides along. -/
def edit {A B C : Type} (k : Complemented A B C) (f : A → A) (b : B) : B :=
  k.merge (f (k.split b).1, (k.split b).2)

/-- An old client that changes nothing destroys nothing. -/
theorem edit_id {A B C : Type} (k : Complemented A B C) (b : B) :
    k.edit (fun a => a) b = b := by
  simp [edit, k.merge_split]

/-- MUST-PRESERVE.  Whatever the old client does, the part it does not
    understand is intact afterwards. -/
theorem edit_preserves_complement {A B C : Type} (k : Complemented A B C)
    (f : A → A) (b : B) : (k.split (k.edit f b)).2 = (k.split b).2 := by
  simp [edit, k.split_merge]

/-- Edits through the complement compose as the edits themselves do. -/
theorem edit_comp {A B C : Type} (k : Complemented A B C) (f g : A → A) (b : B) :
    k.edit g (k.edit f b) = k.edit (fun a => g (f a)) b := by
  simp [edit, k.split_merge]

end Complemented


/-! ## 6. Deliberate breaks and deprecation -/

/-- What a surface offers, and what a client uses, over one universe `U` of
    usable things: an entity, an operation, a field, an option, a behaviour. -/
def Works {U : Type} (uses offers : U → Prop) : Prop := ∀ u, uses u → offers u

/-- A release that is compatible EXCEPT for a declared set of breaks. -/
def CompatExcept {U : Type} (breaks old new : U → Prop) : Prop :=
  ∀ u, old u → ¬ breaks u → new u

/-- With nothing declared, this is plain backward compatibility: a minor. -/
theorem compatExcept_empty {U : Type} (old new : U → Prop) :
    CompatExcept (fun _ => False) old new ↔ Backward old new :=
  ⟨fun h u hu => h u hu (fun f => f), fun h u hu _ => h u hu⟩

/-- THE BREAK SET IS THE UPGRADE REPORT.  A client that uses nothing in the
    declared set is untouched by the release. -/
theorem unaffected {U : Type} {breaks old new uses : U → Prop}
    (h : CompatExcept breaks old new) (hw : Works uses old)
    (clean : ∀ u, uses u → ¬ breaks u) : Works uses new :=
  fun u hu => h u (hw u hu) (clean u hu)

/-- Declared breaks accumulate along a history: across several releases a
    client need only avoid the union of what each declared. -/
theorem CompatExcept.trans {U : Type} {b₁ b₂ a b c : U → Prop}
    (h₁ : CompatExcept b₁ a b) (h₂ : CompatExcept b₂ b c) :
    CompatExcept (fun u => b₁ u ∨ b₂ u) a c :=
  fun u hu hn => h₂ u (h₁ u hu (fun h => hn (Or.inl h))) (fun h => hn (Or.inr h))

/-- When every declared break is a real removal, the report is exact: a client
    using a declared break does stop working. -/
theorem affected {U : Type} {breaks new uses : U → Prop}
    (tight : ∀ u, breaks u → ¬ new u) (u : U) (hu : uses u) (hb : breaks u) :
    ¬ Works uses new :=
  fun hw => tight u hb (hw u hu)

/-- COMPATIBILITY IS A GATE, NOT A LAW.  A release passes when everything it
    removes has been acknowledged.  That is the same statement as being
    compatible except for the acknowledged set, so an acknowledged break is a
    recorded decision and an unacknowledged one is a failed build. -/
def GatePasses {U : Type} (ack old new : U → Prop) : Prop :=
  ∀ u, old u → ¬ new u → ack u

theorem gatePasses_iff {U : Type} (ack old new : U → Prop) :
    GatePasses ack old new ↔ CompatExcept ack old new :=
  ⟨fun h u hu hna => Classical.byContradiction (fun hn => hna (h u hu hn)),
   fun h u hu hn => Classical.byContradiction (fun hna => hn (h u hu hna))⟩

/-- DEPRECATION.  Release 1→2 removes nothing and marks `dep`; release 2→3
    removes only what was marked.  A client that draws no deprecation warning
    on release 2 works on release 3: the warning predicts the break exactly. -/
theorem deprecation_window {U : Type} {v₁ v₂ v₃ dep uses : U → Prop}
    (mark : Backward v₁ v₂) (remove : CompatExcept dep v₂ v₃)
    (hw : Works uses v₁) (unwarned : ∀ u, uses u → ¬ dep u) : Works uses v₃ :=
  fun u hu => remove u (mark u (hw u hu)) (unwarned u hu)


/-! ## 7. The entity catalogue as a naming of wire operations -/

/-- A catalogue says which wire operation, if any, a public name denotes.
    A name is an (entity, operation) pair; a wire operation is a method and a
    path.  Many names may denote one wire operation. -/
def Catalogue (Name Wire : Type) := Name → Option Wire

/-- The runtime gives behaviour to wire operations, whatever they are called. -/
def Runtime (Wire Out : Type) := Wire → Out

/-- An SDK is a runtime seen through a catalogue. -/
def sdk {Name Wire Out : Type} (r : Runtime Wire Out) (κ : Catalogue Name Wire) :
    Name → Option Out :=
  fun n => (κ n).map r

/-- NEW FUNCTIONALITY, OLD CATALOGUE.  The catalogue and the runtime are
    independent: upgrade the runtime under a pinned catalogue, and every name
    that answered still answers, with an answer the upgrade relation accepts. -/
theorem runtime_upgrade_under_pinned_catalogue {Name Wire Out : Type}
    (ok : Out → Out → Prop) (r r' : Runtime Wire Out) (κ : Catalogue Name Wire)
    (h : ∀ w, ok (r w) (r' w)) (n : Name) (o : Out) (hn : sdk r κ n = some o) :
    ∃ o', sdk r' κ n = some o' ∧ ok o o' := by
  unfold sdk at *
  cases hk : κ n with
  | none => simp [hk] at hn
  | some w =>
    simp [hk] at hn
    exact ⟨r' w, by simp, hn ▸ h w⟩

/-- An alias table from old names to new ones is faithful when every old name
    lands on a new name for the same wire operation. -/
def Faithful {N₁ N₂ Wire : Type} (ρ : N₁ → N₂)
    (κ₁ : Catalogue N₁ Wire) (κ₂ : Catalogue N₂ Wire) : Prop :=
  ∀ n w, κ₁ n = some w → κ₂ (ρ n) = some w

/-- A RENAME NEEDS NO RUNTIME LOGIC.  Through a faithful alias table an old
    name behaves exactly as it did, by construction. -/
theorem alias_preserves {N₁ N₂ Wire Out : Type} (r : Runtime Wire Out)
    (κ₁ : Catalogue N₁ Wire) (κ₂ : Catalogue N₂ Wire) (ρ : N₁ → N₂)
    (hρ : Faithful ρ κ₁ κ₂) (n : N₁) (w : Wire) (hn : κ₁ n = some w) :
    sdk r κ₂ (ρ n) = sdk r κ₁ n := by
  simp [sdk, hρ n w hn, hn]

/-- The new catalogue still reaches every wire operation the old one named. -/
def Covers {N₁ N₂ Wire : Type}
    (κ₂ : Catalogue N₂ Wire) (κ₁ : Catalogue N₁ Wire) : Prop :=
  ∀ n w, κ₁ n = some w → ∃ m, κ₂ m = some w

/-- THE OLD CATALOGUE CAN BE KEPT AS ALIASES EXACTLY WHEN THE NEW ONE COVERS
    IT.  A heuristic change regroups and renames the same wire operations, so
    it is always covered; a removed endpoint is not, and nothing could be. -/
theorem alias_table_iff_covers {N₁ N₂ Wire : Type} [Inhabited N₂]
    (κ₁ : Catalogue N₁ Wire) (κ₂ : Catalogue N₂ Wire) :
    (∃ ρ : N₁ → N₂, Faithful ρ κ₁ κ₂) ↔ Covers κ₂ κ₁ := by
  constructor
  · intro ⟨ρ, hρ⟩ n w hn
    exact ⟨ρ n, hρ n w hn⟩
  · intro h
    have pick : ∀ n : N₁, ∃ m : N₂, ∀ w, κ₁ n = some w → κ₂ m = some w := by
      intro n
      cases hk : κ₁ n with
      | none => exact ⟨default, fun w hw => by simp at hw⟩
      | some w =>
        obtain ⟨m, hm⟩ := h n w hk
        exact ⟨m, fun w' hw' => by
          have : w = w' := Option.some.inj hw'
          exact this ▸ hm⟩
    exact ⟨fun n => Classical.choose (pick n),
           fun n w hn => Classical.choose_spec (pick n) w hn⟩

/-- Two catalogues over ONE name space, merged with the new one taking a name
    they both define. -/
def merge {Name Wire : Type} (old new : Catalogue Name Wire) : Catalogue Name Wire :=
  fun n => match new n with
    | some w => some w
    | none => old n

/-- The two agree wherever both define a name. -/
def Agree {Name Wire : Type} (old new : Catalogue Name Wire) : Prop :=
  ∀ n w₁ w₂, old n = some w₁ → new n = some w₂ → w₁ = w₂

/-- BOTH CATALOGUES IN ONE SDK.  If old and new agree on the names they share,
    one SDK serves code written against either. -/
theorem merge_extends_both {Name Wire : Type} (old new : Catalogue Name Wire)
    (h : Agree old new) :
    (∀ n w, new n = some w → merge old new n = some w) ∧
    (∀ n w, old n = some w → merge old new n = some w) := by
  constructor
  · intro n w hn
    simp [merge, hn]
  · intro n w hn
    unfold merge
    cases hk : new n with
    | none => simpa using hn
    | some w₂ =>
      have : w = w₂ := h n w w₂ hn hk
      simp [this]

/-- A COLLISION NEEDS A NAMESPACE.  If one name denotes different wire
    operations before and after, no single catalogue serves both: the old
    surface must live under a qualifier of its own. -/
theorem collision_needs_namespace {Name Wire : Type} (old new : Catalogue Name Wire)
    (n : Name) (w₁ w₂ : Wire) (h₁ : old n = some w₁) (h₂ : new n = some w₂)
    (hne : w₁ ≠ w₂) :
    ¬ ∃ κ : Catalogue Name Wire,
        (∀ n w, old n = some w → κ n = some w) ∧
        (∀ n w, new n = some w → κ n = some w) := by
  intro ⟨κ, ho, hn⟩
  apply hne
  have e₁ := ho n w₁ h₁
  have e₂ := hn n w₂ h₂
  rw [e₁] at e₂
  exact Option.some.inj e₂


/-- THE CATALOGUE LOCK.  The heuristic names wire operations; a lock records
    the names already published.  Naming under a lock takes the recorded name
    where there is one and asks the heuristic only for what is new. -/
def pin {Name Wire : Type} (lock : Wire → Option Name) (heuristic : Wire → Name) :
    Wire → Name :=
  fun w => match lock w with
    | some n => n
    | none => heuristic w

/-- A published name does not move, whatever the heuristic now says. -/
theorem pin_locked {Name Wire : Type} (lock : Wire → Option Name)
    (h h' : Wire → Name) (w : Wire) (n : Name) (hw : lock w = some n) :
    pin lock h w = n ∧ pin lock h' w = n := by
  simp [pin, hw]

/-- A wire operation the lock has not seen is named by the current heuristic. -/
theorem pin_fresh {Name Wire : Type} (lock : Wire → Option Name)
    (h : Wire → Name) (w : Wire) (hw : lock w = none) : pin lock h w = h w := by
  simp [pin, hw]

/-- So two heuristics that differ only on locked operations generate the same
    catalogue: under a lock, a heuristic change cannot rename anything. -/
theorem pin_ignores_heuristic_on_locked {Name Wire : Type}
    (lock : Wire → Option Name) (h h' : Wire → Name)
    (same_on_fresh : ∀ w, lock w = none → h w = h' w) : pin lock h = pin lock h' := by
  funext w
  unfold pin
  cases hk : lock w with
  | none => simpa using same_on_fresh w hk
  | some n => rfl


/-! ## 8. A three-valued gate -/

inductive Verdict where
  | compatible
  | breaking
  | undecided
  deriving DecidableEq, Repr

/-- A checker that is sound in both of the answers it commits to.  It may
    decline to answer; it may not answer wrongly. -/
structure Checker (α : Type) where
  check : Schema α → Schema α → Verdict
  sound_yes : ∀ old new, check old new = Verdict.compatible → Backward old new
  sound_no : ∀ old new, check old new = Verdict.breaking → ¬ Backward old new

/-- The gate passes on `compatible`, and on `undecided` only when told to. -/
def passes (allowUndecided : Bool) : Verdict → Bool
  | Verdict.compatible => true
  | Verdict.breaking => false
  | Verdict.undecided => allowUndecided

/-- A gate that fails on `undecided` never admits a break. -/
theorem strict_gate_is_safe {α : Type} (k : Checker α) (old new : Schema α)
    (h : passes false (k.check old new) = true) : Backward old new := by
  cases hv : k.check old new with
  | compatible => exact k.sound_yes old new hv
  | breaking => simp [hv, passes] at h
  | undecided => simp [hv, passes] at h

end Compat

/-! The axioms each headline result rests on. -/
#print axioms Compat.full_iff_same
#print axioms Compat.replaces_iff
#print axioms Compat.must_ignore
#print axioms Compat.Preserves.comp
#print axioms Compat.no_shim_of_lost_observation
#print axioms Compat.addField_not_downUp
#print axioms Compat.Complemented.edit_preserves_complement
#print axioms Compat.deprecation_window
#print axioms Compat.gatePasses_iff
#print axioms Compat.CompatExcept.trans
#print axioms Compat.runtime_upgrade_under_pinned_catalogue
#print axioms Compat.alias_table_iff_covers
#print axioms Compat.merge_extends_both
#print axioms Compat.collision_needs_namespace
#print axioms Compat.pin_ignores_heuristic_on_locked
#print axioms Compat.strict_gate_is_safe
