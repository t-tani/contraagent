import Contraagent.Remote.Confine.Canary

/-!
# What the check and the run's start refuse, and only that

Of `checkProblems` and `startProblems`, each refusal exactly when its condition holds:

* `here_iff`: a kind with a confinement and no worker (it would run on this host).
* `unconfinable_iff`: a kind with a confinement and a route its backend cannot run confined.
* `unaccepted_iff`: a kind with a confinement and a route that may launch with a credential type
  other than `api_key`, `oauth_token`, `gateway`, `bedrock`, `vertex`, `subscription` and
  `ambient` (the worker host's own identity among them).
* `outside_iff`: a kind with a confinement and a `changes` pattern under no `write` directory.
* `git_iff`: a kind with a confinement whose `changes` patterns may cover `.git` and do not
  leave it out.
* `unoffered_iff`: a kind with a confinement that shows a path of the worker's host, by its
  `read` or a mount, whose declared parent its worker does not offer.
* `underWorkdir_iff`: a kind with a confinement that shows a path of the worker's host, by its
  `read` or a mount, that may be the run's working directory or lie under it once filled in,
  which a launch sees only through its copy.
* `mountOver_iff`, `mountGit_iff`: a kind with a confinement and a mount over a path it writes or
  changes, or whose path names a git directory.
* `mixed_iff`: a kind without a confinement on a worker that a kind with one names.
* `unverified_iff`, `not_linux_refused`, `root_refused`: at the run's start, a worker that a
  kind with a confinement names and that does not confine (macOS among the operating systems,
  and a worker that runs as root).
* `problems_none_has_worker`, `start_none_confines` (C1): with no problem, each kind with a
  confinement has a worker, each of its routes can run confined with an accepted credential, and,
  at the run's start, its worker confines.
-/

namespace Contraagent

theorem KindSpec.mem_problems {facts : RouteFacts} {k : KindSpec} {p : Problem} :
    p ∈ k.problems facts ↔ ∃ c, k.confinement = some c ∧ p ∈ k.problemsUnder facts c := by
  unfold KindSpec.problems
  split <;> simp_all

theorem mem_mixedProblems {ks : List KindSpec} {p : Problem} :
    p ∈ mixedProblems ks ↔ ∃ t ∈ ks, ∃ w, t.sharedWorker ks = some w ∧ p = .mixed w t.name := by
  simp only [mixedProblems, List.mem_filterMap, Option.map_eq_some_iff]
  constructor
  · rintro ⟨t, mem, w, sw, rfl⟩
    exact ⟨t, mem, w, sw, rfl⟩
  · rintro ⟨t, mem, w, sw, rfl⟩
    exact ⟨t, mem, w, sw, rfl⟩

theorem sharedWorker_iff {ks : List KindSpec} {t : KindSpec} {w : String} :
    t.sharedWorker ks = some w ↔
      t.confinement = none ∧ t.worker = some w ∧ ∃ s ∈ ks, s.worker = some w ∧ s.confinement.isSome = true := by
  unfold KindSpec.sharedWorker
  cases hc : t.confinement with
  | some c => simp
  | none =>
    cases hw : t.worker with
    | none => simp
    | some wt =>
      simp only [true_and, Option.some.injEq]
      by_cases any : ks.any (fun s => s.worker == some wt && s.confinement.isSome) = true
      · simp only [any, ↓reduceIte, Option.some.injEq]
        simp only [List.any_eq_true, Bool.and_eq_true, beq_iff_eq] at any
        constructor
        · rintro rfl
          exact ⟨rfl, any⟩
        · rintro ⟨rfl, _⟩
          rfl
      · simp only [any, Bool.false_eq_true, ↓reduceIte]
        simp only [List.any_eq_true, Bool.and_eq_true, beq_iff_eq, not_exists, not_and] at any
        simp only [reduceCtorEq, false_iff, not_and]
        rintro rfl ⟨s, sm, sw, sc⟩
        exact any s sm sw sc

theorem mem_checkProblems {facts : RouteFacts} {ks : List KindSpec} {p : Problem} :
    p ∈ checkProblems facts ks ↔
      (∃ k ∈ ks, ∃ c, k.confinement = some c ∧ p ∈ k.problemsUnder facts c) ∨ p ∈ mixedProblems ks := by
  simp only [checkProblems, List.mem_append, List.mem_flatMap, KindSpec.mem_problems]

/-- A kind with a confinement and no worker would run on this host: refused. -/
theorem here_iff {facts : RouteFacts} {ks : List KindSpec} {name : String} :
    Problem.here name ∈ checkProblems facts ks ↔
      ∃ k ∈ ks, k.name = name ∧ k.confinement.isSome = true ∧ k.worker = none := by
  rw [mem_checkProblems, mem_mixedProblems]
  simp only [KindSpec.problemsUnder, List.mem_append, List.mem_ite_nil_right, List.mem_singleton, List.mem_map,
    List.mem_filter, List.mem_flatMap, List.mem_ite_nil_left, reduceCtorEq, and_false, exists_false, or_false,
    Problem.here.injEq, Option.isNone_iff_eq_none]
  constructor
  · rintro ⟨k, mem, c, conf, none, rfl⟩
    exact ⟨k, mem, rfl, by simp [conf], none⟩
  · rintro ⟨k, mem, rfl, conf, none⟩
    obtain ⟨c, hc⟩ := Option.isSome_iff_exists.mp conf
    exact ⟨k, mem, c, hc, none, rfl⟩

/-- A kind with a confinement and a route its backend cannot run confined: refused. -/
theorem unconfinable_iff {facts : RouteFacts} {ks : List KindSpec} {name : String} {route : String × String × String} :
    Problem.unconfinable name route ∈ checkProblems facts ks ↔
      ∃ k ∈ ks, k.name = name ∧ k.confinement.isSome = true ∧
        ∃ r ∈ k.routes, r.identity = route ∧ facts.confinable r = false := by
  rw [mem_checkProblems, mem_mixedProblems]
  simp only [KindSpec.problemsUnder, List.mem_append, List.mem_ite_nil_right, List.mem_singleton, List.mem_map,
    List.mem_filter, List.mem_flatMap, List.mem_ite_nil_left, reduceCtorEq, and_false, exists_false, or_false,
    false_or, Problem.unconfinable.injEq, Bool.not_eq_true']
  constructor
  · rintro ⟨k, mem, c, conf, h, ⟨hm, hc⟩, rfl, rfl⟩
    exact ⟨k, mem, rfl, by simp [conf], h, hm, rfl, hc⟩
  · rintro ⟨k, mem, rfl, conf, h, hm, rfl, hc⟩
    obtain ⟨c, e⟩ := Option.isSome_iff_exists.mp conf
    exact ⟨k, mem, c, e, h, ⟨hm, hc⟩, rfl, rfl⟩

/-- A kind with a confinement and a route whose credential may be of a type not accepted (the
worker host's own identity, `workload_identity`, among them): refused. -/
theorem unaccepted_iff {facts : RouteFacts} {ks : List KindSpec} {name credential type : String} :
    Problem.unaccepted name credential type ∈ checkProblems facts ks ↔
      ∃ k ∈ ks, k.name = name ∧ k.confinement.isSome = true ∧
        ∃ r ∈ k.routes, r.credential = credential ∧ type ∈ facts.types r ∧ type ∉ acceptedCredentials := by
  rw [mem_checkProblems, mem_mixedProblems]
  simp only [KindSpec.problemsUnder, List.mem_append, List.mem_ite_nil_right, List.mem_singleton, List.mem_map,
    List.mem_filter, List.mem_flatMap, List.mem_ite_nil_left, reduceCtorEq, and_false, exists_false, or_false,
    false_or, Problem.unaccepted.injEq, Bool.not_eq_true']
  constructor
  · rintro ⟨k, mem, c, conf, h, hm, t, ⟨tm, tn⟩, rfl, rfl, rfl⟩
    exact ⟨k, mem, rfl, by simp [conf], h, hm, rfl, tm, fun inn => by rw [List.contains_iff_mem.mpr inn] at tn; cases tn⟩
  · rintro ⟨k, mem, rfl, conf, h, hm, rfl, tm, tn⟩
    obtain ⟨c, e⟩ := Option.isSome_iff_exists.mp conf
    exact ⟨k, mem, c, e, h, hm, type, ⟨tm, Bool.eq_false_iff.mpr fun inn => tn (List.contains_iff_mem.mp inn)⟩, rfl, rfl, rfl⟩

/-- A kind with a confinement and a `changes` pattern under no directory of its `write`: refused. -/
theorem outside_iff {facts : RouteFacts} {ks : List KindSpec} {name pattern : String} :
    Problem.outside name pattern ∈ checkProblems facts ks ↔
      ∃ k ∈ ks, k.name = name ∧ ∃ c, k.confinement = some c ∧ pattern ∈ covering k.changes ∧
        ∀ dir ∈ c.write, withinDir pattern dir = false := by
  rw [mem_checkProblems, mem_mixedProblems]
  simp only [KindSpec.problemsUnder, List.mem_append, List.mem_ite_nil_right, List.mem_singleton, List.mem_map,
    List.mem_filter, List.mem_flatMap, List.mem_ite_nil_left, reduceCtorEq, and_false, exists_false, or_false,
    false_or, Problem.outside.injEq, Bool.not_eq_true', List.any_eq_false]
  constructor
  · rintro ⟨k, mem, c, conf, p, ⟨pm, pw⟩, rfl, rfl⟩
    exact ⟨k, mem, rfl, c, conf, pm, fun d dm => by simpa using pw d dm⟩
  · rintro ⟨k, mem, rfl, c, conf, pm, pw⟩
    exact ⟨k, mem, c, conf, pattern, ⟨pm, fun d dm => by simp [pw d dm]⟩, rfl, rfl⟩

/-- A kind with a confinement whose `changes` patterns may cover `.git` and do not leave it out
(`!.git` or `!.git/**`): refused. -/
theorem git_iff {facts : RouteFacts} {ks : List KindSpec} {name pattern : String} :
    Problem.git name pattern ∈ checkProblems facts ks ↔
      ∃ k ∈ ks, k.name = name ∧ k.confinement.isSome = true ∧ keepsGitOut k.changes = false ∧
        pattern ∈ covering k.changes ∧ coversGit pattern = true := by
  rw [mem_checkProblems, mem_mixedProblems]
  simp only [KindSpec.problemsUnder, List.mem_append, List.mem_ite_nil_right, List.mem_singleton, List.mem_map,
    List.mem_filter, List.mem_flatMap, List.mem_ite_nil_left, reduceCtorEq, and_false, exists_false, or_false,
    false_or, Problem.git.injEq, Bool.not_eq_true']
  constructor
  · rintro ⟨k, mem, c, conf, keeps, p, ⟨pm, pg⟩, rfl, rfl⟩
    exact ⟨k, mem, rfl, by simp [conf], by simpa using keeps, pm, pg⟩
  · rintro ⟨k, mem, rfl, conf, keeps, pm, pg⟩
    obtain ⟨c, e⟩ := Option.isSome_iff_exists.mp conf
    exact ⟨k, mem, c, e, by simp [keeps], pattern, ⟨pm, pg⟩, rfl, rfl⟩

/-- A kind with a confinement that shows a path of the worker's host (by its `read` or a mount)
whose declared parent (the path itself when it names no field) its worker does not offer (its
`read` and `offer`, the path or one above it): refused. -/
theorem unoffered_iff {facts : RouteFacts} {ks : List KindSpec} {name path : String} :
    Problem.unoffered name path ∈ checkProblems facts ks ↔
      ∃ k ∈ ks, k.name = name ∧ ∃ c, k.confinement = some c ∧ path ∈ c.hostPaths ∧
        offers k.offered (declaredParent path) = false := by
  rw [mem_checkProblems, mem_mixedProblems]
  simp only [KindSpec.problemsUnder, List.mem_append, List.mem_ite_nil_right, List.mem_singleton, List.mem_map,
    List.mem_filter, List.mem_flatMap, List.mem_ite_nil_left, reduceCtorEq, and_false, exists_false, or_false,
    false_or, Problem.unoffered.injEq, Bool.not_eq_true']
  constructor
  · rintro ⟨k, mem, c, conf, p, ⟨pm, po⟩, rfl, rfl⟩
    exact ⟨k, mem, rfl, c, conf, pm, po⟩
  · rintro ⟨k, mem, rfl, c, conf, pm, po⟩
    exact ⟨k, mem, c, conf, path, ⟨pm, po⟩, rfl, rfl⟩

/-- A kind with a confinement that shows a path of the worker's host (by its `read` or a mount)
that may be the run's working directory or lie under it once the call's values fill it in
(`inWorkdir`, by `mayUnder`): refused, as the worker would refuse the plan that shows it. -/
theorem underWorkdir_iff {facts : RouteFacts} {ks : List KindSpec} {name path : String} :
    Problem.underWorkdir name path ∈ checkProblems facts ks ↔
      ∃ k ∈ ks, k.name = name ∧ ∃ c, k.confinement = some c ∧ path ∈ c.hostPaths ∧
        inWorkdir k.workdir path = true := by
  rw [mem_checkProblems, mem_mixedProblems]
  simp only [KindSpec.problemsUnder, List.mem_append, List.mem_ite_nil_right, List.mem_singleton, List.mem_map,
    List.mem_filter, List.mem_flatMap, List.mem_ite_nil_left, reduceCtorEq, and_false, exists_false, or_false,
    false_or, Problem.underWorkdir.injEq]
  constructor
  · rintro ⟨k, mem, c, conf, p, ⟨pm, pw⟩, rfl, rfl⟩
    exact ⟨k, mem, rfl, c, conf, pm, pw⟩
  · rintro ⟨k, mem, rfl, c, conf, pm, pw⟩
    exact ⟨k, mem, c, conf, path, ⟨pm, pw⟩, rfl, rfl⟩

/-- A kind with a confinement and a mount over a path it writes or changes: a `write` directory
that is the mount's path, under it or above it, or a `changes` pattern that may cover the mount's
path or a path under it. Refused. -/
theorem mountOver_iff {facts : RouteFacts} {ks : List KindSpec} {name mount over : String} :
    Problem.mountOver name mount over ∈ checkProblems facts ks ↔
      ∃ k ∈ ks, k.name = name ∧ ∃ c, k.confinement = some c ∧ (∃ target, (mount, target) ∈ c.mount) ∧
        over ∈ mountOver c.write k.changes mount := by
  rw [mem_checkProblems, mem_mixedProblems]
  simp only [KindSpec.problemsUnder, List.mem_append, List.mem_ite_nil_right, List.mem_singleton, List.mem_map,
    List.mem_filter, List.mem_flatMap, List.mem_ite_nil_left, reduceCtorEq, and_false, exists_false, or_false,
    false_or, Problem.mountOver.injEq]
  constructor
  · rintro ⟨k, mem, c, conf, m, mm, o, om, rfl, rfl, rfl⟩
    exact ⟨k, mem, rfl, c, conf, ⟨m.2, mm⟩, om⟩
  · rintro ⟨k, mem, rfl, c, conf, ⟨target, mm⟩, om⟩
    exact ⟨k, mem, c, conf, (mount, target), mm, over, om, rfl, rfl, rfl⟩

/-- A kind with a confinement and a mount whose path names a git directory (`gitName`, the
write-back's rule) in one of its segments: refused. -/
theorem mountGit_iff {facts : RouteFacts} {ks : List KindSpec} {name mount : String} :
    Problem.mountGit name mount ∈ checkProblems facts ks ↔
      ∃ k ∈ ks, k.name = name ∧ ∃ c, k.confinement = some c ∧ (∃ target, (mount, target) ∈ c.mount) ∧
        (relSegments mount).any gitName = true := by
  rw [mem_checkProblems, mem_mixedProblems]
  simp only [KindSpec.problemsUnder, List.mem_append, List.mem_ite_nil_right, List.mem_singleton, List.mem_map,
    List.mem_filter, List.mem_flatMap, List.mem_ite_nil_left, reduceCtorEq, and_false, exists_false, or_false,
    false_or, Problem.mountGit.injEq]
  constructor
  · rintro ⟨k, mem, c, conf, m, ⟨⟨pair, pm, rfl⟩, mg⟩, rfl, rfl⟩
    exact ⟨k, mem, rfl, c, conf, ⟨pair.2, pm⟩, mg⟩
  · rintro ⟨k, mem, rfl, c, conf, ⟨target, mm⟩, mg⟩
    exact ⟨k, mem, c, conf, mount, ⟨⟨(mount, target), mm, rfl⟩, mg⟩, rfl, rfl⟩

/-- A kind without a confinement on a worker that a kind with one names: refused. -/
theorem mixed_iff {facts : RouteFacts} {ks : List KindSpec} {worker name : String} :
    Problem.mixed worker name ∈ checkProblems facts ks ↔
      ∃ t ∈ ks, t.name = name ∧ t.confinement = none ∧ t.worker = some worker ∧
        ∃ s ∈ ks, s.worker = some worker ∧ s.confinement.isSome = true := by
  rw [mem_checkProblems, mem_mixedProblems]
  simp only [KindSpec.problemsUnder, List.mem_append, List.mem_ite_nil_right, List.mem_singleton, List.mem_map,
    List.mem_filter, List.mem_flatMap, List.mem_ite_nil_left, reduceCtorEq, and_false, exists_false, or_false,
    false_or, Problem.mixed.injEq]
  constructor
  · rintro ⟨t, mem, w, sw, rfl, rfl⟩
    obtain ⟨none, tw, s⟩ := sharedWorker_iff.mp sw
    exact ⟨t, mem, rfl, none, tw, s⟩
  · rintro ⟨t, mem, rfl, none, tw, s⟩
    exact ⟨t, mem, worker, sharedWorker_iff.mpr ⟨none, tw, s⟩, rfl, rfl⟩

theorem mem_confinedWorkers {ks : List KindSpec} {w : String} :
    w ∈ confinedWorkers ks ↔ ∃ k ∈ ks, k.confinement.isSome = true ∧ k.worker = some w := by
  simp only [confinedWorkers, List.mem_eraseDups, List.mem_filterMap]
  constructor
  · rintro ⟨k, mem, h⟩
    by_cases c : k.confinement.isSome = true
    · simp only [c, ↓reduceIte] at h
      exact ⟨k, mem, c, h⟩
    · simp [c] at h
  · rintro ⟨k, mem, c, h⟩
    exact ⟨k, mem, by simp [c, h]⟩

/-- At the run's start, a worker that a kind with a confinement names and that does not confine
is refused, for the reason its hello gives; and no other worker is. -/
theorem unverified_iff {facts : RouteFacts} {ks : List KindSpec} {hello : String → Hello} {w : String}
    {why : Unconfining} :
    Problem.unverified w why ∈ startProblems facts ks hello ↔
      (∃ k ∈ ks, k.confinement.isSome = true ∧ k.worker = some w) ∧ (hello w).why = some why := by
  simp only [startProblems, List.mem_append, List.mem_filterMap, Option.map_eq_some_iff, Problem.unverified.injEq]
  constructor
  · rintro (inCheck | ⟨w', mem, why', h, rfl, rfl⟩)
    · rcases mem_checkProblems.mp inCheck with ⟨k, _, c, _, p⟩ | m
      · simp [KindSpec.problemsUnder] at p
      · obtain ⟨_, _, _, _, e⟩ := mem_mixedProblems.mp m
        cases e
    · exact ⟨mem_confinedWorkers.mp mem, h⟩
  · rintro ⟨named, h⟩
    exact .inr ⟨w, mem_confinedWorkers.mpr named, why, h, rfl, rfl⟩

/-- A worker on macOS, or any system but Linux, that a kind with a confinement names is refused at
the run's start. -/
theorem not_linux_refused {facts : RouteFacts} {ks : List KindSpec} {hello : String → Hello} {w : String}
    (named : ∃ k ∈ ks, k.confinement.isSome = true ∧ k.worker = some w) (os : (hello w).os ≠ "linux") :
    Problem.unverified w (.notLinux (hello w).os) ∈ startProblems facts ks hello :=
  unverified_iff.mpr ⟨named, by simp [Hello.why, os]⟩

/-- A worker on Linux with bubblewrap that runs as root, and that a kind with a confinement
names, is refused at the run's start for that. -/
theorem root_refused {facts : RouteFacts} {ks : List KindSpec} {hello : String → Hello} {w : String}
    (named : ∃ k ∈ ks, k.confinement.isSome = true ∧ k.worker = some w) (os : (hello w).os = "linux")
    (bw : (hello w).bwrap = .found) (root : (hello w).root = true) :
    Problem.unverified w .root ∈ startProblems facts ks hello :=
  unverified_iff.mpr ⟨named, (Hello.root_iff (hello w)).mpr ⟨os, bw, root⟩⟩

/-- C1: with no problem, each kind with a confinement has a worker, and each of its routes can
run confined and launches only with an accepted credential. -/
theorem problems_none_has_worker {facts : RouteFacts} {ks : List KindSpec} (none : checkProblems facts ks = [])
    {k : KindSpec} (mem : k ∈ ks) (confined : k.confinement.isSome = true) :
    k.worker.isSome = true ∧ ∀ r ∈ k.routes, facts.confinable r = true ∧ ∀ t ∈ facts.types r, t ∈ acceptedCredentials := by
  have absent : ∀ p, p ∉ checkProblems facts ks := by simp [none]
  refine ⟨?_, fun h hm => ⟨?_, fun t tm => ?_⟩⟩
  · cases w : k.worker with
    | some _ => rfl
    | none => exact absurd (here_iff.mpr ⟨k, mem, rfl, confined, w⟩) (absent _)
  · cases c : facts.confinable h with
    | true => rfl
    | false => exact absurd (unconfinable_iff.mpr ⟨k, mem, rfl, confined, h, hm, rfl, c⟩) (absent _)
  · exact Classical.byContradiction fun na => absent _ (unaccepted_iff.mpr ⟨k, mem, rfl, confined, h, hm, rfl, tm, na⟩)

/-- C1: with no problem at the run's start, each kind with a confinement has a worker that
confines. -/
theorem start_none_confines {facts : RouteFacts} {ks : List KindSpec} {hello : String → Hello}
    (none : startProblems facts ks hello = []) {k : KindSpec} (mem : k ∈ ks) (confined : k.confinement.isSome = true) :
    ∃ w, k.worker = some w ∧ (hello w).confines = true := by
  have checked : checkProblems facts ks = [] := by
    simp only [startProblems, List.append_eq_nil_iff] at none
    exact none.1
  obtain ⟨w, hw⟩ := Option.isSome_iff_exists.mp (problems_none_has_worker checked mem confined).1
  refine ⟨w, hw, ?_⟩
  cases why : (hello w).why with
  | none => simp [Hello.confines, why]
  | some r =>
    have := unverified_iff (facts := facts) |>.mpr ⟨⟨k, mem, confined, hw⟩, why⟩
    rw [none] at this
    cases this

/-- info: 'Contraagent.start_none_confines' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms start_none_confines

end Contraagent
