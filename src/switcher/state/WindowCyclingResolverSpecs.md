# WindowCyclingResolver — Specs

## Summary

`WindowCyclingResolver` finds the next eligible window index in a circular list. The caller supplies
eligibility, allowing the same wrap behavior to skip hidden windows and, when configured, windows outside
the current Space without changing which windows are displayed.

## Test scenarios

### A. Circular eligible selection
- **testSkipsIneligibleEntriesAndWrapsForward** — forward cycling wraps past the last index and skips
  entries that do not qualify.
- **testSkipsIneligibleEntriesAndWrapsBackward** — backward cycling wraps before index zero and skips
  entries that do not qualify.
- **testReturnsNilWhenNoCandidateIsEligible** — an empty list or a full pass with no eligible candidate
  returns `nil`.
