---
description: A screen that is already decided and now goes into the real app.
max_turns: 6
allowed_tools: [Read, Glob, Grep, Skill]
---

We're going with the tabs for the account area: Profile, Billing, Team. Put them into the app, the three pages are there already:

```tsx
export function AccountRoutes() {
  return (
    <Routes>
      <Route path="/account" element={<ProfilePage />} />
      <Route path="/account/billing" element={<BillingPage />} />
      <Route path="/account/team" element={<TeamPage />} />
    </Routes>
  );
}
```
