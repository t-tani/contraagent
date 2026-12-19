import Contraagent.Remote.Confine

/-!
# A plan allows only what its confinement does

Of `compile` and the meaning of a plan's mounts and Landlock rules (`view`, `Plan.allows`):

* `Plan.sees_listed`, `Plan.unlisted_absent` (C2): a path a plan shows is under a shared path,
  the copy, the state directory, the sockets, the new `/tmp`, the new `/proc` or `/dev`, a
  link's name that leads under a shared path, or a mount's path under the copy, which shows a
  path under a shared path; any other path does not exist in it, but as a directory above a
  mount.
* `Plan.writes_listed` (C3): a path a plan lets a process write is under `/tmp` or `/dev`, or
  under a writable directory of the copy or the state directory and under no file shown
  read-only.
* `Plan.readOnly_unwritten`, `Plan.mount_unwritten` (C4): no plan lets a process write a file it
  shows read-only, nor under a mount of the kind.
* `Plan.mount_shows_shared` (C2, C12): a mount of the kind shows, under the copy, a path of the
  worker's host that is under a shared path, apart from the worker's home, `/tmp` and every
  hidden path.
* `Plan.only_egress` (C5, the plan's part): the only sockets a plan mounts are those of the
  directory of the launch's sockets (its egress's, and the one of its requests to the run), the
  launch has its own network namespace and keeps the descriptors 0, 1 and 2 alone, and the
  egress lets through the confinement's, the worker's and the route's names.
* `compile_ok_sound`, `compile_error_missing`, `compile_error_misplaced`, `compile_complete`
  (C7): a plan that is made rests on every mechanism and allows only what the confinement
  does; a plan is refused when a mechanism was not measured, and then names exactly those, or
  when its paths are misplaced; and it is made otherwise.
* `Plan.copies_apart` (C9): two launches with their own paths share only shared paths, read-only.
* `Plan.env_listed` (C11): a plan's variables are its own, the agent's state variables, the
  backend's, the credential's, `Pipeline(env=)`'s, the run's `CONTRAAGENT_*` and the egress's.
* `Plan.apart_worker`, `Plan.shared_unwritten` (C12, the plan's part): nothing a plan shows of
  the worker's host is under a hidden path (the file of records, the run's working directory),
  the launch has its own PID namespace, and no shared path (the installs among them) is
  writable.
* `Plan.secret_unshown`, `Plan.addOn_read_only`: no file the coding agent's backend names as
  holding a secret is shown, and the coding agent's add-ons a kind asks for are shown read-only,
  apart from every secret, the worker's home and `/tmp`.
* `Restriction.allows_more`, `Descends.allows`: a Landlock layer more never allows more, so a
  process allows at most what the first process of its launch does.
* `Plan.rules_write_within`: the Landlock rules alone keep writes in the writable directories,
  the state directory, `/tmp` and `/dev`, whatever the mounts.
* `Plan.cwd_shown`: a plan's working directory is under the launch's copy.
-/

namespace Contraagent

theorem prefix_iff {a b : HostPath} : a.isPrefixOf b = true ↔ a <+: b :=
  List.isPrefixOf_iff_prefix

theorem pathsApart_iff {a b : HostPath} : pathsApart a b = true ↔ ¬ a <+: b ∧ ¬ b <+: a := by
  unfold pathsApart
  rw [← prefix_iff, ← prefix_iff]
  cases a.isPrefixOf b <;> cases b.isPrefixOf a <;> decide

theorem pathsApart_comm (a b : HostPath) : pathsApart a b = pathsApart b a := by
  simp [pathsApart, Bool.and_comm]

/-- Two paths apart are not both above one path. -/
theorem apart_not_both {a b p : HostPath} (h : pathsApart a b = true) (ha : a <+: p) (hb : b <+: p) : False := by
  obtain ⟨n1, n2⟩ := pathsApart_iff.mp h
  rcases List.prefix_or_prefix_of_prefix ha hb with h' | h'
  · exact n1 h'
  · exact n2 h'

/-- A path under one of two paths apart is apart from the other. -/
theorem apart_below {a b a' : HostPath} (h : pathsApart a b = true) (under : a <+: a') : pathsApart a' b = true := by
  obtain ⟨n1, _⟩ := pathsApart_iff.mp h
  refine pathsApart_iff.mpr ⟨fun h' => n1 (under.trans h'), fun h' => apart_not_both h under h'⟩

/-- What a pair of paths that `misplaced` finds nothing of gives. -/
structure ConfineInput.Placed (i : ConfineInput) : Prop where
  home : ∀ x ∈ i.own, i.home <+: x
  links : ∀ l ∈ i.links, ∃ s ∈ i.shared, s <+: l.2
  mounts : ∀ m ∈ i.mounts, ∃ s ∈ i.shared, s <+: m.2
  pairs : ∀ ab ∈ i.pairs, pathsApart ab.1 ab.2 = true
  entries : ∀ ab ∈ i.entryPairs, pathsApart ab.1 ab.2 = true
  holes : ∀ o ∈ i.holes, ∃ h ∈ i.hide, h <+: o ∧ o.length = h.length + 1
  kept : ∀ k ∈ i.kindRead, ∀ h ∈ i.hide, ¬ k <+: h ∧ (h <+: k → hiddenAt i.hide i.holes k = false)
  hidden : ∀ ab ∈ i.hidePairs, pathsApart ab.1 ab.2 = true

theorem ConfineInput.placed {i : ConfineInput} (h : i.misplaced = none) : i.Placed := by
  unfold ConfineInput.misplaced at h
  split at h
  · cases h
  · rename_i none_out
    split at h
    · cases h
    · rename_i none_link
      split at h
      · cases h
      · rename_i none_mount
        split at h
        · cases h
        · rename_i none_hole
          split at h
          · cases h
          · rename_i none_left
            have apart : ∀ ab ∈ i.pairs ++ i.entryPairs ++ i.hidePairs, pathsApart ab.1 ab.2 = true := fun ab mem => by
              have := List.find?_eq_none.mp h ab mem
              simpa using this
            refine ⟨fun x mem => ?_, fun l mem => ?_, fun m mem => ?_,
              fun ab mem => apart ab (List.mem_append_left _ (List.mem_append_left _ mem)),
              fun ab mem => apart ab (List.mem_append_left _ (List.mem_append_right _ mem)), fun o om => ?_, fun k km e em => ?_,
              fun ab mem => apart ab (List.mem_append_right _ mem)⟩
            · have := List.find?_eq_none.mp none_out x mem
              simpa [prefix_iff] using this
            · have := List.find?_eq_none.mp none_link l mem
              simp only [Bool.not_eq_true', Bool.not_eq_false, List.any_eq_true] at this
              obtain ⟨s, sm, sh⟩ := this
              exact ⟨s, sm, prefix_iff.mp sh⟩
            · have := List.find?_eq_none.mp none_mount m mem
              simp only [Bool.not_eq_true', Bool.not_eq_false, List.any_eq_true] at this
              obtain ⟨s, sm, sh⟩ := this
              exact ⟨s, sm, prefix_iff.mp sh⟩
            · have := List.find?_eq_none.mp none_hole o om
              simp only [Bool.not_eq_true', Bool.not_eq_false, List.any_eq_true, Bool.and_eq_true, beq_iff_eq] at this
              obtain ⟨hp, hm, pre, len⟩ := this
              exact ⟨hp, hm, prefix_iff.mp pre, len⟩
            · have := List.find?_eq_none.mp none_left (k, e)
                (List.mem_flatMap.mpr ⟨k, km, List.mem_map.mpr ⟨e, em, rfl⟩⟩)
              simp only [Bool.or_eq_true, Bool.and_eq_true, not_or, not_and, Bool.not_eq_true] at this
              exact ⟨fun h' => by rw [prefix_iff.mpr h'] at this; exact absurd this.1 (by decide),
                fun h' => this.2 (prefix_iff.mpr h')⟩

namespace ConfineInput.Placed

variable {i : ConfineInput} (pl : i.Placed)
include pl

theorem copy_state : pathsApart i.copy i.state = true := pl.pairs (i.copy, i.state) (by simp [ConfineInput.pairs])
theorem copy_socket : pathsApart i.copy i.socket = true := pl.pairs (i.copy, i.socket) (by simp [ConfineInput.pairs])
theorem state_socket : pathsApart i.state i.socket = true := pl.pairs (i.state, i.socket) (by simp [ConfineInput.pairs])

theorem own_tmp {x : HostPath} (mem : x ∈ i.own) : pathsApart x i.tmp = true :=
  pl.pairs (x, i.tmp) (by simp only [ConfineInput.pairs, List.mem_append, List.mem_map]; exact .inl (.inl (.inl (.inr ⟨x, mem, rfl⟩))))

theorem shared_home {s : HostPath} (mem : s ∈ i.shared) : pathsApart s i.home = true :=
  pl.pairs (s, i.home) (by simp only [ConfineInput.pairs, List.mem_append, List.mem_flatMap, List.mem_map]; exact .inl (.inl (.inr ⟨s, mem, i.home, by simp, rfl⟩)))

theorem shared_tmp {s : HostPath} (mem : s ∈ i.shared) : pathsApart s i.tmp = true :=
  pl.pairs (s, i.tmp) (by simp only [ConfineInput.pairs, List.mem_append, List.mem_flatMap, List.mem_map]; exact .inl (.inl (.inr ⟨s, mem, i.tmp, by simp, rfl⟩)))

theorem shared_unshown {s h : HostPath} (mem : s ∈ i.shared) (hid : h ∈ i.unshown) : pathsApart s h = true :=
  pl.pairs (s, h) (by simp only [ConfineInput.pairs, List.mem_append, List.mem_flatMap, List.mem_map]; exact .inl (.inl (.inr ⟨s, mem, h, by simp [hid], rfl⟩)))

theorem unshown_own {h x : HostPath} (hid : h ∈ i.unshown) (mem : x ∈ i.own) : pathsApart h x = true :=
  pl.pairs (h, x) (by simp only [ConfineInput.pairs, List.mem_append, List.mem_flatMap, List.mem_map]; exact .inl (.inr ⟨h, hid, x, mem, rfl⟩))

theorem shared_hidden {s h : HostPath} (mem : s ∈ i.shared) (hid : h ∈ i.hidden) : pathsApart s h = true :=
  pl.shared_unshown mem (List.mem_append_left _ hid)

theorem hidden_own {h x : HostPath} (hid : h ∈ i.hidden) (mem : x ∈ i.own) : pathsApart h x = true :=
  pl.unshown_own (List.mem_append_left _ hid) mem

theorem mount_area {m : HostPath × HostPath} (mm : m ∈ i.mounts) {w : HostPath} (wm : w ∈ i.areas) :
    pathsApart (i.copy ++ m.1) (i.copy ++ w) = true :=
  pl.pairs _ (by simp only [ConfineInput.pairs, List.mem_append, List.mem_flatMap, List.mem_map]; exact .inr ⟨m, mm, w, wm, rfl⟩)

theorem entry_apart {e x : HostPath} (em : e ∈ i.entries) (xm : x ∈ [i.home, i.tmp] ++ i.shared) :
    pathsApart e x = true :=
  pl.entries (e, x) (by
    simp only [ConfineInput.entryPairs, List.mem_append, List.mem_flatMap, List.mem_map]
    exact .inl (.inl ⟨e, em, x, List.mem_append.mp xm, rfl⟩))

theorem proc_dev : pathsApart i.proc i.dev = true :=
  pl.entries (i.proc, i.dev) (by simp [ConfineInput.entryPairs])

/-- A shared path is apart from every path of the launch. -/
theorem shared_own {s x : HostPath} (mem : s ∈ i.shared) (own : x ∈ i.own) : pathsApart s x = true := by
  rw [pathsApart_comm]
  exact apart_below (by rw [pathsApart_comm]; exact pl.shared_home mem) (pl.home x own)

end ConfineInput.Placed

theorem proc_entry (i : ConfineInput) : i.proc ∈ i.entries := by simp [ConfineInput.entries]
theorem dev_entry (i : ConfineInput) : i.dev ∈ i.entries := by simp [ConfineInput.entries]
theorem link_entry {i : ConfineInput} {l : HostPath × HostPath} (mem : l ∈ i.links) : l.1 ∈ i.entries :=
  List.mem_append_right _ (List.mem_map.mpr ⟨l, mem, rfl⟩)

theorem copy_own (i : ConfineInput) : i.copy ∈ i.own := by simp [ConfineInput.own]
theorem state_own (i : ConfineInput) : i.state ∈ i.own := by simp [ConfineInput.own]
theorem socket_own (i : ConfineInput) : i.socket ∈ i.own := by simp [ConfineInput.own]

/-- A plan that is made: every mechanism was measured, its paths are placed, and it is the
input's. -/
theorem compile_ok {f : List Mechanism} {i : ConfineInput} {pl : Plan} (h : compile f i = .ok pl) :
    (∀ m ∈ Mechanism.all, m ∈ f) ∧ i.misplaced = none ∧ pl = i.plan := by
  unfold compile at h
  simp only at h
  split at h
  · cases h
  · rename_i none_missing
    split at h
    · cases h
    · rename_i placed
      cases h
      refine ⟨fun m mem => ?_, placed, rfl⟩
      have : (Mechanism.all.filter fun m => !f.contains m) = [] := by simpa using none_missing
      have := List.filter_eq_nil_iff.mp this m mem
      simpa using this

theorem Mechanism.mem_all (m : Mechanism) : m ∈ Mechanism.all := by
  cases m <;> simp [Mechanism.all]

/-! ## The mounts of a plan -/

theorem view_mem {binds : List Bind} {p : HostPath} {b : Bind} (h : view binds p = some b) :
    b ∈ binds ∧ b.path <+: p := by
  have := List.mem_of_getLast? h
  rw [List.mem_filter] at this
  exact ⟨this.1, prefix_iff.mp this.2⟩

/-- A path that a mount of the later part of a list covers shows a mount of that part. -/
theorem view_later {xs ys : List Bind} {p : HostPath} {y : Bind} (hy : y ∈ ys) (cov : y.path <+: p) :
    ∃ z ∈ ys, view (xs ++ ys) p = some z := by
  unfold view
  rw [List.filter_append, List.getLast?_append]
  have ne : ys.filter (·.path.isPrefixOf p) ≠ [] :=
    List.ne_nil_of_mem (List.mem_filter.mpr ⟨hy, prefix_iff.mpr cov⟩)
  obtain ⟨z, hz⟩ : ∃ z, (ys.filter (·.path.isPrefixOf p)).getLast? = some z := by
    cases h : (ys.filter (·.path.isPrefixOf p)).getLast? with
    | none => exact absurd (List.getLast?_eq_none_iff.mp h) ne
    | some z => exact ⟨z, rfl⟩
  exact ⟨z, (List.mem_filter.mp (List.mem_of_getLast? hz)).1, by simp [hz]⟩

/-- The mounts up to the writable ones. -/
def ConfineInput.first (i : ConfineInput) : List Bind :=
  [⟨i.proc, .proc⟩, ⟨i.dev, .dev⟩] ++ i.links.map (fun l => ⟨l.1, .link l.2⟩) ++ i.shared.map (fun p => ⟨p, .readOnly⟩) ++ [⟨i.copy, .readOnly⟩] ++
    i.areas.map (fun w => ⟨i.copy ++ w, .writable⟩) ++ [⟨i.state, .writable⟩, ⟨i.tmp, .fresh⟩]

/-- The mounts after the writable ones: the read-only files again, the mounts, and the sockets. -/
def ConfineInput.last (i : ConfineInput) : List Bind :=
  i.readOnly.map (fun f => ⟨i.copy ++ f, .readOnly⟩) ++ i.mounts.map (fun m => ⟨i.copy ++ m.1, .mounted m.2⟩) ++
    [⟨i.socket, .egress⟩]

theorem ConfineInput.binds_split (i : ConfineInput) : i.binds = i.first ++ i.last := by
  simp [ConfineInput.binds, ConfineInput.first, ConfineInput.last]

theorem ConfineInput.last_mode {i : ConfineInput} {b : Bind} (h : b ∈ i.last) :
    b.mode = .readOnly ∨ (∃ s, b.mode = .mounted s) ∨ b.mode = .egress := by
  simp only [ConfineInput.last, List.mem_append, List.mem_map, List.mem_singleton] at h
  rcases h with (⟨_, _, rfl⟩ | ⟨m, _, rfl⟩) | rfl
  · exact .inl rfl
  · exact .inr (.inl ⟨m.2, rfl⟩)
  · exact .inr (.inr rfl)

/-- Each mount of a plan: `/proc` or `/dev` new, a link, a shared path or the copy read-only, a
writable directory of the copy or the state directory writable, `/tmp` new, a read-only file
again, a mount of the kind, or the sockets. -/
theorem ConfineInput.mem_binds {i : ConfineInput} {b : Bind} (h : b ∈ i.binds) :
    (b.path = i.proc ∧ b.mode = .proc) ∨ (b.path = i.dev ∧ b.mode = .dev) ∨
      (∃ l ∈ i.links, b.path = l.1 ∧ b.mode = .link l.2) ∨ (b.path ∈ i.shared ∧ b.mode = .readOnly) ∨ (b.path = i.copy ∧ b.mode = .readOnly) ∨
      (∃ w ∈ i.areas, b.path = i.copy ++ w ∧ b.mode = .writable) ∨ (b.path = i.state ∧ b.mode = .writable) ∨
      (b.path = i.tmp ∧ b.mode = .fresh) ∨ (∃ f ∈ i.readOnly, b.path = i.copy ++ f ∧ b.mode = .readOnly) ∨
      (∃ m ∈ i.mounts, b.path = i.copy ++ m.1 ∧ b.mode = .mounted m.2) ∨ (b.path = i.socket ∧ b.mode = .egress) := by
  simp only [ConfineInput.binds, List.mem_append, List.mem_map, List.mem_cons, List.not_mem_nil, or_false] at h
  rcases h with ((((((((rfl | rfl) | ⟨l, lm, rfl⟩) | ⟨p, mem, rfl⟩) | rfl) | ⟨w, mem, rfl⟩) | rfl | rfl) |
    ⟨f, mem, rfl⟩) | ⟨m, mm, rfl⟩) | rfl
  · exact .inl ⟨rfl, rfl⟩
  · exact .inr (.inl ⟨rfl, rfl⟩)
  · exact .inr (.inr (.inl ⟨l, lm, rfl, rfl⟩))
  · exact .inr (.inr (.inr (.inl ⟨mem, rfl⟩)))
  · exact .inr (.inr (.inr (.inr (.inl ⟨rfl, rfl⟩))))
  · exact .inr (.inr (.inr (.inr (.inr (.inl ⟨w, mem, rfl, rfl⟩)))))
  · exact .inr (.inr (.inr (.inr (.inr (.inr (.inl ⟨rfl, rfl⟩))))))
  · exact .inr (.inr (.inr (.inr (.inr (.inr (.inr (.inl ⟨rfl, rfl⟩)))))))
  · exact .inr (.inr (.inr (.inr (.inr (.inr (.inr (.inr (.inl ⟨f, mem, rfl, rfl⟩))))))))
  · exact .inr (.inr (.inr (.inr (.inr (.inr (.inr (.inr (.inr (.inl ⟨m, mm, rfl, rfl⟩)))))))))
  · exact .inr (.inr (.inr (.inr (.inr (.inr (.inr (.inr (.inr (.inr ⟨rfl, rfl⟩)))))))))

/-- Each mount that shows a path of the worker's host is a shared path's, read-only, or under a
path of the launch's own. -/
theorem ConfineInput.mem_binds_host {i : ConfineInput} {b : Bind} (h : b ∈ i.binds) (host : b.mode.host = true) :
    (b.path ∈ i.shared ∧ b.mode = .readOnly) ∨ ∃ x ∈ i.own, x <+: b.path := by
  rcases i.mem_binds h with ⟨_, m⟩ | ⟨_, m⟩ | ⟨_, _, _, m⟩ | s | ⟨e, _⟩ | ⟨w, _, e, _⟩ | ⟨e, _⟩ | ⟨_, m⟩ |
    ⟨f, _, e, _⟩ | ⟨_, _, e, _⟩ | ⟨e, _⟩
  · simp [m, Mode.host] at host
  · simp [m, Mode.host] at host
  · simp [m, Mode.host] at host
  · exact .inl s
  · exact .inr ⟨i.copy, copy_own i, e ▸ List.prefix_refl _⟩
  · exact .inr ⟨i.copy, copy_own i, e ▸ List.prefix_append _ _⟩
  · exact .inr ⟨i.state, state_own i, e ▸ List.prefix_refl _⟩
  · simp [m, Mode.host] at host
  · exact .inr ⟨i.copy, copy_own i, e ▸ List.prefix_append _ _⟩
  · exact .inr ⟨i.copy, copy_own i, e ▸ List.prefix_append _ _⟩
  · exact .inr ⟨i.socket, socket_own i, e ▸ List.prefix_refl _⟩

/-- A path a writable or new mount shows is under no mount of the later part: no file shown
read-only and no mount of the kind. -/
theorem ConfineInput.last_over {i : ConfineInput} {p : HostPath} {b : Bind} (v : view i.binds p = some b)
    (mode : b.mode = .writable ∨ b.mode = .fresh ∨ b.mode = .proc ∨ b.mode = .dev) {y : Bind} (ym : y ∈ i.last) :
    ¬ y.path <+: p := by
  intro cov
  rw [i.binds_split] at v
  obtain ⟨z, zmem, vz⟩ := view_later (xs := i.first) (ys := i.last) ym cov
  rw [v] at vz
  cases vz
  rcases ConfineInput.last_mode zmem with m | ⟨_, m⟩ | m <;> rcases mode with m' | m' | m' | m' <;> rw [m] at m' <;> cases m'

/-- A path a writable or new mount shows is under no file shown read-only. -/
theorem ConfineInput.no_rebind_over {i : ConfineInput} {p : HostPath} {b : Bind} (v : view i.binds p = some b)
    (mode : b.mode = .writable ∨ b.mode = .fresh ∨ b.mode = .proc ∨ b.mode = .dev) {f : HostPath}
    (mem : f ∈ i.readOnly) : ¬ (i.copy ++ f) <+: p :=
  i.last_over v mode (y := ⟨i.copy ++ f, .readOnly⟩)
    (List.mem_append_left _ (List.mem_append_left _ (List.mem_map_of_mem (f := fun f => (⟨i.copy ++ f, .readOnly⟩ : Bind)) mem)))

/-- A path a writable or new mount shows is under no mount of the kind. -/
theorem ConfineInput.no_write_under_mount {i : ConfineInput} {p : HostPath} {b : Bind} (v : view i.binds p = some b)
    (mode : b.mode = .writable ∨ b.mode = .fresh ∨ b.mode = .proc ∨ b.mode = .dev) {m : HostPath × HostPath}
    (mem : m ∈ i.mounts) : ¬ (i.copy ++ m.1) <+: p :=
  i.last_over v mode (y := ⟨i.copy ++ m.1, .mounted m.2⟩)
    (List.mem_append_left _ (List.mem_append_right _
      (List.mem_map_of_mem (f := fun m => (⟨i.copy ++ m.1, .mounted m.2⟩ : Bind)) mem)))

/-! ## What a plan shows and lets a process write -/

/-- C2: what a plan shows is under a shared path, the copy, the state directory or the sockets,
or is the launch's new `/tmp`, `/proc` or `/dev`, a link's name that leads to a path the
confinement lets the launch read, or under a mount's path under the copy, which shows a path
the confinement lets the launch read. -/
theorem Plan.sees_listed {f : List Mechanism} {i : ConfineInput} {pl : Plan} (ok : compile f i = .ok pl)
    {p : HostPath} {b : Bind} (v : view pl.binds p = some b) :
    (b.mode = .fresh ∧ i.tmp <+: p) ∨ (b.mode = .proc ∧ i.proc <+: p) ∨ (b.mode = .dev ∧ i.dev <+: p) ∨
      (∃ l ∈ i.links, b.mode = .link l.2 ∧ l.1 <+: p ∧ i.reads l.2 = true) ∨
      (∃ m ∈ i.mounts, b.mode = .mounted m.2 ∧ (i.copy ++ m.1) <+: p ∧ i.reads m.2 = true) ∨ i.reads p = true := by
  have placed := ConfineInput.placed (compile_ok ok).2.1
  obtain ⟨_, _, rfl⟩ := compile_ok ok
  obtain ⟨mem, cov⟩ := view_mem v
  have under : ∀ q, ∀ x ∈ i.shared ++ i.own, x <+: q → i.reads q = true := fun q x xm h =>
    List.any_eq_true.mpr ⟨x, xm, prefix_iff.mpr h⟩
  rcases i.mem_binds mem with ⟨e, m⟩ | ⟨e, m⟩ | ⟨l, lm, e, m⟩ | ⟨s, _⟩ | ⟨e, _⟩ | ⟨w, _, e, _⟩ | ⟨e, _⟩ | ⟨e, m⟩ |
    ⟨g, _, e, _⟩ | ⟨n, nm, e, m⟩ | ⟨e, _⟩
  · exact .inr (.inl ⟨m, e ▸ cov⟩)
  · exact .inr (.inr (.inl ⟨m, e ▸ cov⟩))
  · obtain ⟨s, sm, sh⟩ := placed.links l lm
    exact .inr (.inr (.inr (.inl ⟨l, lm, m, e ▸ cov, under l.2 s (List.mem_append_left _ sm) sh⟩)))
  · exact .inr (.inr (.inr (.inr (.inr (under p _ (List.mem_append_left _ s) cov)))))
  · exact .inr (.inr (.inr (.inr (.inr (under p i.copy (List.mem_append_right _ (copy_own i)) (e ▸ cov))))))
  · exact .inr (.inr (.inr (.inr (.inr (under p i.copy (List.mem_append_right _ (copy_own i)) ((List.prefix_append _ _).trans (e ▸ cov)))))))
  · exact .inr (.inr (.inr (.inr (.inr (under p i.state (List.mem_append_right _ (state_own i)) (e ▸ cov))))))
  · exact .inl ⟨m, e ▸ cov⟩
  · exact .inr (.inr (.inr (.inr (.inr (under p i.copy (List.mem_append_right _ (copy_own i)) ((List.prefix_append _ _).trans (e ▸ cov)))))))
  · obtain ⟨s, sm, sh⟩ := placed.mounts n nm
    exact .inr (.inr (.inr (.inr (.inl ⟨n, nm, m, e ▸ cov, under n.2 s (List.mem_append_left _ sm) sh⟩))))
  · exact .inr (.inr (.inr (.inr (.inr (under p i.socket (List.mem_append_right _ (socket_own i)) (e ▸ cov))))))

/-- C2: a path that is not under what the confinement lets the launch read, nor under `/tmp`,
`/proc`, `/dev` or a link's name, does not exist in the plan, but as a directory above a
mount. -/
theorem Plan.unlisted_absent {f : List Mechanism} {i : ConfineInput} {pl : Plan} (ok : compile f i = .ok pl)
    {p : HostPath} (unread : i.reads p = false) (untmp : ¬ i.tmp <+: p) (unmade : ∀ e ∈ i.entries, ¬ e <+: p) :
    view pl.binds p = none ∧ (present pl.binds p = true → ∃ b ∈ pl.binds, p <+: b.path) := by
  have none : view pl.binds p = none := by
    cases v : view pl.binds p with
    | none => rfl
    | some b =>
      rcases Plan.sees_listed ok v with ⟨_, t⟩ | ⟨_, t⟩ | ⟨_, t⟩ | ⟨l, lm, _, t, _⟩ | ⟨_, _, _, t, _⟩ | r
      · exact absurd t untmp
      · exact absurd t (unmade _ (proc_entry i))
      · exact absurd t (unmade _ (dev_entry i))
      · exact absurd t (unmade _ (link_entry lm))
      · have : i.reads p = true :=
          List.any_eq_true.mpr ⟨i.copy, List.mem_append_right _ (copy_own i),
            prefix_iff.mpr ((List.prefix_append _ _).trans t)⟩
        rw [unread] at this; cases this
      · rw [unread] at r; cases r
  refine ⟨none, fun pres => ?_⟩
  simp only [present, none, Option.isSome_none, Bool.false_or, List.any_eq_true] at pres
  obtain ⟨b, mem, h⟩ := pres
  exact ⟨b, mem, prefix_iff.mp h⟩

theorem mountAllows_write {binds : List Bind} {p : HostPath} (h : mountAllows binds ⟨p, true⟩ = true) :
    ∃ b, view binds p = some b ∧ (b.mode = .writable ∨ b.mode = .fresh ∨ b.mode = .proc ∨ b.mode = .dev) := by
  unfold mountAllows at h
  split at h
  · rename_i b v
    refine ⟨b, v, ?_⟩
    simp only [Bool.not_true, Bool.false_or, Bool.or_eq_true, beq_iff_eq] at h
    rcases h with ((h | h) | h) | h
    · exact .inl h
    · exact .inr (.inl h)
    · exact .inr (.inr (.inl h))
    · exact .inr (.inr (.inr h))
  · cases h

theorem Plan.allows_mount {pl : Plan} {a : Access} (h : pl.allows a = true) : mountAllows pl.binds a = true := by
  simp only [Plan.allows, Restriction.allows, Plan.root, Bool.and_eq_true] at h
  exact h.1

theorem Plan.allows_layer {pl : Plan} {a : Access} (h : pl.allows a = true) : layerAllows pl.rules a = true := by
  simp only [Plan.allows, Restriction.allows, Plan.root, Bool.and_eq_true, List.all_cons, List.all_nil,
    Bool.and_true] at h
  exact h.2

/-- The Landlock rules of a plan alone let a process write only under a writable directory of
the copy, the state directory, `/tmp` or `/dev`, whatever the mounts. -/
theorem Plan.rules_write_within {f : List Mechanism} {i : ConfineInput} {pl : Plan} (ok : compile f i = .ok pl)
    {p : HostPath} (h : layerAllows pl.rules ⟨p, true⟩ = true) :
    (∃ w ∈ i.areas, (i.copy ++ w) <+: p) ∨ i.state <+: p ∨ i.tmp <+: p ∨ i.dev <+: p := by
  obtain ⟨_, _, rfl⟩ := compile_ok ok
  simp only [layerAllows, ConfineInput.plan, ConfineInput.rules, List.any_eq_true, Bool.and_eq_true,
    List.mem_append, List.mem_map, List.mem_cons, List.not_mem_nil, or_false] at h
  obtain ⟨r, mem, cov, wr⟩ := h
  rcases mem with ((((⟨_, _, rfl⟩ | rfl) | ⟨w, wm, rfl⟩) | rfl | rfl | rfl | rfl | rfl) | ⟨_, _, rfl⟩)
  · cases wr
  · cases wr
  · exact .inl ⟨w, wm, prefix_iff.mp cov⟩
  · exact .inr (.inl (prefix_iff.mp cov))
  · exact .inr (.inr (.inl (prefix_iff.mp cov)))
  · cases wr
  · cases wr
  · exact .inr (.inr (.inr (prefix_iff.mp cov)))
  · cases wr

/-- C3: what a plan lets a process write is under `/tmp` or `/dev`, or under a writable
directory of the copy or the state directory and under no file shown read-only. A write under
`/proc` passes its mount and no Landlock rule. -/
theorem Plan.writes_listed {f : List Mechanism} {i : ConfineInput} {pl : Plan} (ok : compile f i = .ok pl)
    {p : HostPath} (w : pl.allows ⟨p, true⟩ = true) : i.tmp <+: p ∨ i.dev <+: p ∨ i.writes p = true := by
  have m := Plan.allows_mount w
  have within := Plan.rules_write_within ok (Plan.allows_layer w)
  have placed := ConfineInput.placed (compile_ok ok).2.1
  obtain ⟨_, _, rfl⟩ := compile_ok ok
  obtain ⟨b, v, mode⟩ := mountAllows_write m
  obtain ⟨mem, cov⟩ := view_mem v
  have clear : (i.readOnly.any fun g => (i.copy ++ g).isPrefixOf p) = false := by
    rw [Bool.eq_false_iff]
    intro h
    obtain ⟨g, gm, gh⟩ := List.any_eq_true.mp h
    exact i.no_rebind_over v mode gm (prefix_iff.mp gh)
  have home : i.home ∈ [i.home, i.tmp] ++ i.shared := by simp
  rcases i.mem_binds mem with ⟨e, _⟩ | ⟨e, _⟩ | ⟨_, _, _, e⟩ | ⟨_, e⟩ | ⟨_, e⟩ | ⟨w, wm, e, _⟩ | ⟨e, _⟩ | ⟨e, _⟩ |
    ⟨_, _, _, e⟩ | ⟨_, _, _, e⟩ | ⟨_, e⟩
  · exfalso
    have pc : i.proc <+: p := e ▸ cov
    have ph := placed.entry_apart (proc_entry i) home
    rcases within with ⟨d, _, dh⟩ | sh | th | dv
    · exact apart_not_both ph pc ((placed.home _ (copy_own i)).trans ((List.prefix_append _ _).trans dh))
    · exact apart_not_both ph pc ((placed.home _ (state_own i)).trans sh)
    · exact apart_not_both (placed.entry_apart (proc_entry i) (by simp)) pc th
    · exact apart_not_both placed.proc_dev pc dv
  · exact .inr (.inl (e ▸ cov))
  · rcases mode with m' | m' | m' | m' <;> rw [e] at m' <;> cases m'
  · rcases mode with m' | m' | m' | m' <;> rw [e] at m' <;> cases m'
  · rcases mode with m' | m' | m' | m' <;> rw [e] at m' <;> cases m'
  · refine .inr (.inr ?_)
    simp only [ConfineInput.writes, clear, Bool.not_false, Bool.and_true, Bool.or_eq_true, List.any_eq_true]
    exact .inl ⟨w, wm, prefix_iff.mpr (e ▸ cov)⟩
  · refine .inr (.inr ?_)
    simp only [ConfineInput.writes, clear, Bool.not_false, Bool.and_true, Bool.or_eq_true]
    exact .inr (prefix_iff.mpr (e ▸ cov))
  · exact .inl (e ▸ cov)
  · rcases mode with m' | m' | m' | m' <;> rw [e] at m' <;> cases m'
  · rcases mode with m' | m' | m' | m' <;> rw [e] at m' <;> cases m'
  · rcases mode with m' | m' | m' | m' <;> rw [e] at m' <;> cases m'

/-- C4: no plan lets a process write a file it shows read-only. -/
theorem Plan.readOnly_unwritten {f : List Mechanism} {i : ConfineInput} {pl : Plan} (ok : compile f i = .ok pl)
    {g : HostPath} (mem : g ∈ i.readOnly) {p : HostPath} (cov : (i.copy ++ g) <+: p) :
    pl.allows ⟨p, true⟩ = false := by
  rw [Bool.eq_false_iff]
  intro w
  have m := Plan.allows_mount w
  obtain ⟨_, _, rfl⟩ := compile_ok ok
  obtain ⟨b, v, mode⟩ := mountAllows_write m
  exact (ConfineInput.no_rebind_over v mode mem) cov

/-- C4: no plan lets a process write under a mount of the kind. -/
theorem Plan.mount_unwritten {f : List Mechanism} {i : ConfineInput} {pl : Plan} (ok : compile f i = .ok pl)
    {m : HostPath × HostPath} (mem : m ∈ i.mounts) {p : HostPath} (cov : (i.copy ++ m.1) <+: p) :
    pl.allows ⟨p, true⟩ = false := by
  rw [Bool.eq_false_iff]
  intro w
  have mw := Plan.allows_mount w
  obtain ⟨_, _, rfl⟩ := compile_ok ok
  obtain ⟨b, v, mode⟩ := mountAllows_write mw
  exact (ConfineInput.no_write_under_mount v mode mem) cov

/-- C2, C12: the path of the worker's host that a mount of the kind shows is under a shared path,
and apart from the worker's home, `/tmp` and every hidden path (the file of records, the run's
working directory). -/
theorem Plan.mount_shows_shared {f : List Mechanism} {i : ConfineInput} {pl : Plan} (ok : compile f i = .ok pl)
    {m : HostPath × HostPath} (mem : m ∈ i.mounts) :
    (∃ s ∈ i.shared, s <+: m.2) ∧ ∀ x ∈ [i.home, i.tmp] ++ i.hidden, pathsApart m.2 x = true := by
  have placed := ConfineInput.placed (compile_ok ok).2.1
  obtain ⟨s, sm, sh⟩ := placed.mounts m mem
  refine ⟨⟨s, sm, sh⟩, fun x xm => ?_⟩
  simp only [List.mem_append, List.mem_cons, List.not_mem_nil, or_false] at xm
  rcases xm with (rfl | rfl) | hid
  · exact apart_below (placed.shared_home sm) sh
  · exact apart_below (placed.shared_tmp sm) sh
  · exact apart_below (placed.shared_hidden sm hid) sh

/-- C12: no plan lets a process write under a shared path: the coding agent's install and the
worker's among them. -/
theorem Plan.shared_unwritten {f : List Mechanism} {i : ConfineInput} {pl : Plan} (ok : compile f i = .ok pl)
    {s : HostPath} (mem : s ∈ i.shared) {p : HostPath} (cov : s <+: p) : pl.allows ⟨p, true⟩ = false := by
  rw [Bool.eq_false_iff]
  intro w
  have placed := ConfineInput.placed (compile_ok ok).2.1
  rcases Plan.writes_listed ok w with t | d | wr
  · exact apart_not_both (placed.shared_tmp mem) cov t
  · exact apart_not_both (placed.entry_apart (dev_entry i) (List.mem_append_right _ mem)) d cov
  · simp only [ConfineInput.writes, Bool.and_eq_true, Bool.or_eq_true, List.any_eq_true] at wr
    rcases wr.1 with ⟨d, _, dh⟩ | sh
    · have apart := placed.shared_own mem (copy_own i)
      rw [pathsApart_comm] at apart
      exact apart_not_both (apart_below apart (List.prefix_append i.copy d)) (prefix_iff.mp dh) cov
    · have apart := placed.shared_own mem (state_own i)
      exact apart_not_both apart cov (prefix_iff.mp sh)

/-- What a plan shows of the worker's host is under no path no plan shows (`unshown`: the hidden
ones and the backend's secrets): a path under one shows nothing, or only what is no path of the
worker's host (the launch's new `/tmp`, `/proc` or `/dev`, or a link's name). -/
theorem Plan.apart_unshown {f : List Mechanism} {i : ConfineInput} {pl : Plan} (ok : compile f i = .ok pl)
    {h : HostPath} (hid : h ∈ i.unshown) :
    (∀ b ∈ pl.binds, b.mode.host = true → pathsApart b.path h = true) ∧
      (∀ p, h <+: p → ∀ b, view pl.binds p = some b → b.mode.host = false) := by
  obtain ⟨_, placed, rfl⟩ := compile_ok ok
  have placed := ConfineInput.placed placed
  have bindsApart : ∀ b ∈ i.binds, b.mode.host = true → pathsApart b.path h = true := by
    intro b mem host
    rcases i.mem_binds_host mem host with ⟨s, _⟩ | ⟨x, xm, under⟩
    · exact placed.shared_unshown s hid
    · rw [pathsApart_comm] at ⊢
      have := placed.unshown_own hid xm
      rw [pathsApart_comm] at this ⊢
      exact apart_below this under
  refine ⟨bindsApart, fun p cov b v => ?_⟩
  obtain ⟨mem, bcov⟩ := view_mem v
  cases host : b.mode.host
  · rfl
  · exact absurd (apart_not_both (bindsApart b mem host) bcov cov) id

/-- C12: what a plan shows of the worker's host is under no hidden path (the file of records,
the run's working directory): a path under one shows nothing, or only what is no path of the
worker's host (the launch's new `/tmp`, `/proc` or `/dev`, or a link's name). -/
theorem Plan.apart_worker {f : List Mechanism} {i : ConfineInput} {pl : Plan} (ok : compile f i = .ok pl)
    {h : HostPath} (hid : h ∈ i.hidden) :
    (∀ b ∈ pl.binds, b.mode.host = true → pathsApart b.path h = true) ∧
      (∀ p, h <+: p → ∀ b, view pl.binds p = some b → b.mode.host = false) ∧
      Namespace.pid ∈ pl.namespaces ∧ pl.fds = [0, 1, 2] := by
  obtain ⟨apart, under⟩ := Plan.apart_unshown ok (List.mem_append_left _ hid)
  obtain ⟨_, _, rfl⟩ := compile_ok ok
  exact ⟨apart, under, by simp [ConfineInput.plan], rfl⟩

/-- No file the coding agent's backend names as holding a secret (`Needs.secrets`: its logins,
its settings and config files) is shown: nothing a plan shows of the worker's host is the file,
above it or under it, and a path under it shows nothing of the worker's host. -/
theorem Plan.secret_unshown {f : List Mechanism} {i : ConfineInput} {pl : Plan} (ok : compile f i = .ok pl)
    {s : HostPath} (secret : s ∈ i.needs.secrets) :
    (∀ b ∈ pl.binds, b.mode.host = true → pathsApart b.path s = true) ∧
      (∀ p, s <+: p → ∀ b, view pl.binds p = some b → b.mode.host = false) :=
  Plan.apart_unshown ok (List.mem_append_right _ secret)

/-- An add-on of the coding agent that its kind asks for is shown read-only: the plan mounts it
read-only at its own path, lets no process write under it, and it is apart from every file of a
secret, from the worker's home and from `/tmp`. -/
theorem Plan.addOn_read_only {f : List Mechanism} {i : ConfineInput} {pl : Plan} (ok : compile f i = .ok pl)
    {a : HostPath} (mem : a ∈ i.addOns) :
    (⟨a, .readOnly⟩ : Bind) ∈ pl.binds ∧ (∀ p, a <+: p → pl.allows ⟨p, true⟩ = false) ∧
      (∀ s ∈ i.needs.secrets, pathsApart a s = true) ∧ pathsApart a i.home = true ∧ pathsApart a i.tmp = true := by
  have shared : a ∈ i.shared := by simp [ConfineInput.shared, mem]
  have placed := ConfineInput.placed (compile_ok ok).2.1
  obtain ⟨_, _, rfl⟩ := compile_ok ok
  refine ⟨?_, fun p cov => Plan.shared_unwritten ok shared cov, fun s sm => placed.shared_unshown shared
    (List.mem_append_right _ sm), placed.shared_home shared, placed.shared_tmp shared⟩
  simp [ConfineInput.plan, ConfineInput.binds, shared]

/-- C5, the plan's part: the only sockets a plan mounts are in the directory of the launch's
sockets (its egress's, and the one of its requests to the run); the launch has its own
network namespace and keeps the descriptors 0, 1 and 2 alone; and the egress lets through the
confinement's names, the worker's and the route's. -/
theorem Plan.only_egress {f : List Mechanism} {i : ConfineInput} {pl : Plan} (ok : compile f i = .ok pl) :
    (∀ b ∈ pl.binds, b.mode = .egress → b.path = i.socket) ∧ Namespace.net ∈ pl.namespaces ∧
      pl.fds = [0, 1, 2] ∧ pl.names = i.network ++ i.workerNetwork ++ i.needs.names := by
  obtain ⟨_, _, rfl⟩ := compile_ok ok
  refine ⟨fun b mem e => ?_, by simp [ConfineInput.plan], rfl, rfl⟩
  rcases i.mem_binds mem with ⟨_, m⟩ | ⟨_, m⟩ | ⟨_, _, _, m⟩ | ⟨_, m⟩ | ⟨_, m⟩ | ⟨_, _, _, m⟩ | ⟨_, m⟩ | ⟨_, m⟩ |
    ⟨_, _, _, m⟩ | ⟨_, _, _, m⟩ | ⟨p, _⟩
  all_goals first | exact p | (rw [m] at e; cases e)

/-! ## `compile` -/

/-- C7: a plan that is made rests on every mechanism, and lets a process make only an access
its confinement permits. -/
theorem compile_ok_sound {f : List Mechanism} {i : ConfineInput} {pl : Plan} (ok : compile f i = .ok pl) :
    (∀ m, m ∈ f) ∧ ∀ a, pl.allows a = true → i.permits a = true := by
  refine ⟨fun m => (compile_ok ok).1 m (Mechanism.mem_all m), fun a allowed => ?_⟩
  obtain ⟨p, write⟩ := a
  cases write with
  | true =>
    rcases Plan.writes_listed ok allowed with t | d | w
    · simp [ConfineInput.permits, prefix_iff.mpr t]
    · simp [ConfineInput.permits, ConfineInput.systemPermits, prefix_iff.mpr d]
    · simp [ConfineInput.permits, w]
  | false =>
    have m := Plan.allows_mount allowed
    unfold mountAllows at m
    split at m
    · rename_i b v
      have sys : i.systemPermits ⟨p, false⟩ = true → i.permits ⟨p, false⟩ = true := fun h => by
        simp [ConfineInput.permits, h]
      rcases Plan.sees_listed ok v with ⟨_, t⟩ | ⟨_, t⟩ | ⟨_, t⟩ | ⟨l, lm, _, t, _⟩ | ⟨_, _, _, t, _⟩ | r
      · simp [ConfineInput.permits, prefix_iff.mpr t]
      · exact sys (by simp [ConfineInput.systemPermits, prefix_iff.mpr t])
      · exact sys (by simp [ConfineInput.systemPermits, prefix_iff.mpr t])
      · exact sys (by
          simp only [ConfineInput.systemPermits, Bool.not_false, Bool.and_true, Bool.true_and, Bool.or_eq_true]
          exact .inr (List.any_eq_true.mpr ⟨l, lm, prefix_iff.mpr t⟩))
      · have : i.reads p = true :=
          List.any_eq_true.mpr ⟨i.copy, List.mem_append_right _ (copy_own i),
            prefix_iff.mpr ((List.prefix_append _ _).trans t)⟩
        simp [ConfineInput.permits, this]
      · simp [ConfineInput.permits, r]
    · cases m

/-- C7: a plan refused for its mechanisms names exactly those the worker did not measure, and
at least one. -/
theorem compile_error_missing {f : List Mechanism} {i : ConfineInput} {ms : List Mechanism}
    (h : compile f i = .error (.missing ms)) : ms ≠ [] ∧ ∀ m, m ∈ ms ↔ m ∉ f := by
  unfold compile at h
  simp only at h
  split at h
  · rename_i some_missing
    cases h
    refine ⟨by simpa using some_missing, fun m => ?_⟩
    simp [List.mem_filter, Mechanism.mem_all]
  · split at h <;> cases h

/-- C7: a plan refused for its paths was refused with every mechanism measured, for a path of
the launch not under the worker's home, a link to a path under no shared path, a mount that
shows a path under no shared path, a hole not one entry below a hidden path, a path the kind
shows that holds a hidden path or is hidden itself, or two paths that must be apart and are
not. -/
theorem compile_error_misplaced {f : List Mechanism} {i : ConfineInput} {a b : HostPath}
    (h : compile f i = .error (.misplaced a b)) :
    (∀ m, m ∈ f) ∧ ((a = i.home ∧ b ∈ i.own ∧ ¬ i.home <+: b) ∨ ((a, b) ∈ i.links ∧ ∀ s ∈ i.shared, ¬ s <+: b) ∨
      (∃ m ∈ i.mounts, a = i.copy ++ m.1 ∧ b = m.2 ∧ ∀ s ∈ i.shared, ¬ s <+: b) ∨
      (a = b ∧ a ∈ i.holes ∧ ∀ h ∈ i.hide, ¬ (h <+: a ∧ a.length = h.length + 1)) ∨
      (a ∈ i.kindRead ∧ b ∈ i.hide ∧ (a <+: b ∨ (b <+: a ∧ hiddenAt i.hide i.holes a = true))) ∨
      ((a, b) ∈ i.pairs ++ i.entryPairs ++ i.hidePairs ∧ pathsApart a b = false)) := by
  unfold compile at h
  simp only at h
  split at h
  · cases h
  · rename_i none_missing
    have all : ∀ m, m ∈ f := by
      intro m
      have : (Mechanism.all.filter fun m => !f.contains m) = [] := by simpa using none_missing
      have := List.filter_eq_nil_iff.mp this m (Mechanism.mem_all m)
      simpa using this
    refine ⟨all, ?_⟩
    split at h
    · rename_i ab found
      cases h
      unfold ConfineInput.misplaced at found
      split at found
      · rename_i x fx
        cases found
        have := List.find?_some fx
        exact .inl ⟨rfl, List.mem_of_find?_eq_some fx, fun h' => by simp [prefix_iff.mpr h'] at this⟩
      · split at found
        · rename_i l fl
          cases found
          have := List.find?_some fl
          refine .inr (.inl ⟨List.mem_of_find?_eq_some fl, fun s sm sh => ?_⟩)
          simp only [Bool.not_eq_true', List.any_eq_false] at this
          exact this s sm (prefix_iff.mpr sh)
        · split at found
          · rename_i m fm
            cases found
            have := List.find?_some fm
            refine .inr (.inr (.inl ⟨m, List.mem_of_find?_eq_some fm, rfl, rfl, fun s sm sh => ?_⟩))
            simp only [Bool.not_eq_true', List.any_eq_false] at this
            exact this s sm (prefix_iff.mpr sh)
          · split at found
            · rename_i o fo
              cases found
              have holds := List.find?_some fo
              refine .inr (.inr (.inr (.inl ⟨rfl, List.mem_of_find?_eq_some fo, fun h hm ⟨pre, len⟩ => ?_⟩)))
              simp only [Bool.not_eq_true', List.any_eq_false, Bool.and_eq_true, beq_iff_eq, not_and] at holds
              exact holds h hm (prefix_iff.mpr pre) len
            · split at found
              · rename_i ke fk
                cases found
                have mem := List.mem_of_find?_eq_some fk
                have holds := List.find?_some fk
                obtain ⟨k, km, kem⟩ := List.mem_flatMap.mp mem
                obtain ⟨e, em, ee⟩ := List.mem_map.mp kem
                cases ee
                simp only [Bool.or_eq_true, Bool.and_eq_true] at holds
                refine .inr (.inr (.inr (.inr (.inl ⟨km, em, ?_⟩))))
                rcases holds with above | ⟨below, out⟩
                · exact .inl (prefix_iff.mp above)
                · exact .inr ⟨prefix_iff.mp below, out⟩
              · have := List.find?_some found
                exact .inr (.inr (.inr (.inr (.inr ⟨List.mem_of_find?_eq_some found, by simpa using this⟩))))
    · cases h

/-- C7: with every mechanism measured and its paths placed, the plan is made. -/
theorem compile_complete {f : List Mechanism} {i : ConfineInput} (all : ∀ m, m ∈ f)
    (placed : i.misplaced = none) : compile f i = .ok i.plan := by
  simp [compile, placed, all]

/-! ## Two launches, and the variables -/

/-- C9: two launches of a worker whose own paths are apart show one path of the worker's host
only when both show it from a shared path, read-only. -/
theorem Plan.copies_apart {f₁ f₂ : List Mechanism} {i₁ i₂ : ConfineInput} {pl₁ pl₂ : Plan}
    (ok₁ : compile f₁ i₁ = .ok pl₁) (ok₂ : compile f₂ i₂ = .ok pl₂) (home : i₁.home = i₂.home)
    (apart : ∀ x ∈ i₁.own, ∀ y ∈ i₂.own, pathsApart x y = true) {p : HostPath} {b₁ b₂ : Bind}
    (v₁ : view pl₁.binds p = some b₁) (v₂ : view pl₂.binds p = some b₂) (host₁ : b₁.mode.host = true)
    (host₂ : b₂.mode.host = true) :
    (b₁.path ∈ i₁.shared ∧ b₁.mode = .readOnly) ∧ (b₂.path ∈ i₂.shared ∧ b₂.mode = .readOnly) := by
  obtain ⟨_, placed₁, rfl⟩ := compile_ok ok₁
  obtain ⟨_, placed₂, rfl⟩ := compile_ok ok₂
  have placed₁ := ConfineInput.placed placed₁
  have placed₂ := ConfineInput.placed placed₂
  obtain ⟨mem₁, cov₁⟩ := view_mem v₁
  obtain ⟨mem₂, cov₂⟩ := view_mem v₂
  rcases i₁.mem_binds_host mem₁ host₁ with s₁ | ⟨x, xm, xu⟩ <;>
    rcases i₂.mem_binds_host mem₂ host₂ with s₂ | ⟨y, ym, yu⟩
  · exact ⟨s₁, s₂⟩
  · exfalso
    have sh := placed₁.shared_home s₁.1
    rw [home] at sh
    have := apart_below (by rw [pathsApart_comm]; exact sh) (placed₂.home y ym)
    exact apart_not_both this (yu.trans cov₂) cov₁
  · exfalso
    have sh := placed₂.shared_home s₂.1
    rw [← home] at sh
    have := apart_below (by rw [pathsApart_comm]; exact sh) (placed₁.home x xm)
    exact apart_not_both this (xu.trans cov₁) cov₂
  · exact absurd (apart_not_both (apart x xm y ym) (xu.trans cov₁) (yu.trans cov₂)) id

/-- C11: a plan's variables are `HOME` and `TMPDIR`, the agent's state variables, the backend's,
the credential's, `Pipeline(env=)`'s, the run's `CONTRAAGENT_*` and the egress's: none is the
worker's own. -/
theorem Plan.env_listed {f : List Mechanism} {i : ConfineInput} {pl : Plan} (ok : compile f i = .ok pl)
    {v : String × String} (mem : v ∈ pl.env) :
    v.1 = "HOME" ∨ v.1 = "TMPDIR" ∨ (∃ s ∈ stateVariables i.agent, v.1 = s.1) ∨ v ∈ i.needs.env ∨
      v ∈ i.credentialEnv ∨ v ∈ i.pipelineEnv ∨ (v ∈ i.runEnv ∧ v.1.startsWith "CONTRAAGENT_" = true) ∨
      v ∈ egressEnv i.port := by
  obtain ⟨_, _, rfl⟩ := compile_ok ok
  simp only [ConfineInput.plan, ConfineInput.env, List.mem_append, List.mem_cons, List.mem_map,
    List.mem_filter, List.not_mem_nil, or_false] at mem
  rcases mem with ((((((rfl | rfl) | ⟨s, sm, rfl⟩) | n) | c) | e) | r) | g
  · exact .inl rfl
  · exact .inr (.inl rfl)
  · exact .inr (.inr (.inl ⟨s, sm, rfl⟩))
  · exact .inr (.inr (.inr (.inl n)))
  · exact .inr (.inr (.inr (.inr (.inl c))))
  · exact .inr (.inr (.inr (.inr (.inr (.inl e)))))
  · exact .inr (.inr (.inr (.inr (.inr (.inr (.inl r))))))
  · exact .inr (.inr (.inr (.inr (.inr (.inr (.inr g))))))

/-! ## Layers -/

/-- A Landlock layer more never allows more. -/
theorem Restriction.allows_more (r : Restriction) (more : List (List Rule)) (a : Access)
    (h : ({ r with layers := r.layers ++ more } : Restriction).allows a = true) : r.allows a = true := by
  simp only [Restriction.allows, List.all_append, Bool.and_eq_true] at h ⊢
  exact ⟨h.1, h.2.1⟩

/-- A process of a launch sees its first process's mounts, its connections are judged by the
same names, its PID namespace is the same, and it allows at most what that process does. -/
theorem Descends.allows {root r : Restriction} (d : Descends root r) :
    r.binds = root.binds ∧ r.names = root.names ∧ r.pid = root.pid ∧ ∀ a, r.allows a = true → root.allows a = true := by
  induction d with
  | refl => exact ⟨rfl, rfl, rfl, fun _ h => h⟩
  | child more _ ih =>
    obtain ⟨b, n, p, ih⟩ := ih
    exact ⟨b, n, p, fun a h => ih a (Restriction.allows_more _ more a h)⟩

/-- A plan's working directory is under the launch's copy, which the confinement lets it read. -/
theorem Plan.cwd_shown {f : List Mechanism} {i : ConfineInput} {pl : Plan} (ok : compile f i = .ok pl) :
    pl.cwd = i.copy ++ i.workdir ∧ i.reads pl.cwd = true := by
  obtain ⟨_, _, rfl⟩ := compile_ok ok
  exact ⟨rfl, List.any_eq_true.mpr ⟨i.copy, List.mem_append_right _ (copy_own i), prefix_iff.mpr (List.prefix_append _ _)⟩⟩

/-- The translation is sound: what a plan lets a process write is what its confinement lets the
launch write, and what it shows is what the confinement lets it read. -/
theorem Plan.sound {f : List Mechanism} {i : ConfineInput} {pl : Plan} (ok : compile f i = .ok pl) {a : Access}
    (h : pl.allows a = true) : i.permits a = true :=
  (compile_ok_sound ok).2 a h

/-- info: 'Contraagent.Plan.sound' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Plan.sound

end Contraagent
