<!-- ditto-guard -->
## 🔁 Ditto Guard

Found **3** function(s) that reinvent existing behaviour (**1** proven divergence(s) by execution):

- 🔴 **PROVEN divergence** — `formatCurrency` (`src/billing/format.ts:12`) reinvents `toMoneyString` (`src/shared/money.ts:40`) — already used by 2 module(s)
- 🔴 **PROVEN duplicate** (identical output on 6/6 inputs) — `shortenText` (`src/utils/string.ts:42`) reinvents `truncateText` (`src/shared/formatting.ts:118`) — already used by 3 module(s)
  <details>
  <summary>Mark this duplicate as intentional</summary>

  Add to `.dittoignore`:
  ```ini
  [suppressions]
  a1b2:c3d4 # Intentional duplicate: shortenText (src/utils/string.ts) <-> truncateText (src/shared/formatting.ts)
  ```
  </details>
- 🟡 suspected — `loadUserProfile` (`src/profile/load.ts:8`) reinvents `fetchUserProfile` (`src/users/api.ts:15`)

_Analysed 3 changed function(s). PROVEN divergence = ran in a sandbox and outputs differed. PROVEN duplicate = ran in a sandbox and outputs matched on every input._
