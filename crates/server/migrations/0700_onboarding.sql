-- Admin onboarding (0700+).

-- The first-run setup wizard (/admin/setup) is for fresh installs only. Migrations run before
-- the first admin is created, so an existing install is one that already has a user: mark its
-- onboarding done so it never sees the wizard.
INSERT OR IGNORE INTO settings(key, value)
SELECT 'onboarding_done', 'true' WHERE EXISTS (SELECT 1 FROM users);
