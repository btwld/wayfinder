---
name: assess-knowledge-bundle
description: Audit an entire OKF bundle against its Wayfinder Profile chain and produce a Profile Review Report. Use on request for a whole-bundle review, migration assessment or adoption check.
disable-model-invocation: true
---

# Assess a knowledge bundle

Identify the requested bundle and revision. For several bundles, assess each
against its own binding and report each outcome separately. Keep an audit
read-only unless the user also requested repairs.

1. Collect `validate` from the matching MCP server or run
   `wayfinder validate <bundle> --output json`. In project mode select by
   `bundles[].path`. Record OKF, Profile state and findings, diagnostics,
   summary and gate. Preserve an incomplete result.
2. Use the [shared assessment](../author-knowledge-bundle/references/profile-assessment.md)
   and [Profile chain](../author-knowledge-bundle/SKILL.md#load-the-profile-chain)
   guidance. Use the installed skill family if available. For server
   skills, load `author-knowledge-bundle` from that server with host approval
   before reading its references. The project's installed Profile skills
   supply the judgment checks.
3. Review every concept and each applicable review-map check, root first.
   Read the guidance each check names. Record inaccessible files and skipped
   checks. A passing validator alone cannot complete the assessment.
4. Return the Profile Review Report in the interaction or PR. If the chain
   cannot be selected, report `NEEDS HUMAN` with the missing context. If
   repairs were authorized, rerun validation and reassess the changed tree.

If the shared reference is unavailable, report the scope, gate, evidence,
checks you could perform and what prevented a full review. Never issue a
passing review based on partial access.
