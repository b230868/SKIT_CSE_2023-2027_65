# Release checklist

Release: ______________   Date: ______________   Done by: ______________

## Code
- [ ] All team branches merged into `main`; `git status` is clean
- [ ] `flutter analyze` shows no issues
- [ ] `flutter test` passes
- [ ] No debug prints, test accounts or hard-coded keys in the code

## Configuration
- [ ] `.env` filled with production values; `scripts\check_env.ps1` passes
- [ ] Only the public anon / publishable key is used

## Database
- [ ] Backup / export taken
- [ ] SQL files applied in order (DATABASE_SETUP.md)
- [ ] `s5_verify_report_workflows.sql`: every row PASS
- [ ] T&P and faculty accounts created

## Build and deploy
- [ ] `scripts\build_web.ps1` finished without errors
- [ ] Previous build kept for rollback
- [ ] New build copied to the server (or Docker image started)
- [ ] Site opens over HTTPS

## After deployment (smoke test, see DEPLOYMENT.md section 8)
- [ ] Login and role-based dashboards
- [ ] Apply, upload, notification, report PDF
- [ ] Location permission and geo-tagged progress
- [ ] Faculty / T&P approval screens
- [ ] Release notes sent to the mentor
