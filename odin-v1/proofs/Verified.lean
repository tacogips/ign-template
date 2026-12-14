@[export raven_clamp]
def clamp (pos limit : UInt32) : UInt32 :=
  if pos ≤ limit then pos else limit

theorem clamp_spec (pos limit : UInt32) :
    clamp pos limit ≤ limit ∧ (pos ≤ limit → clamp pos limit = pos) := by
  unfold clamp
  by_cases h : pos ≤ limit <;> simp [h]
