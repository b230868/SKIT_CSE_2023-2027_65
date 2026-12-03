# Environment configuration

The application reads its backend settings from a `.env` file in the project
root. The file is ignored by Git. `.env.example` lists the variable names; use
exactly the names in your `.env.example`.

| Setting | Where to find it | Public? |
|---|---|---|
| Supabase project URL | Supabase > Project Settings > API | Yes |
| Supabase anon / publishable key | Supabase > Project Settings > API | Yes (protected by RLS) |
| Service role / secret key | Same page | NO - never put it in `.env` or the app |

## Rules
1. Never commit `.env`. Commit only `.env.example` with placeholder values.
2. Use the anon / publishable key only. The service role key bypasses all
   security rules.
3. Use separate Supabase projects (or at least separate keys) for development
   and production, and keep each in its own `.env`.
4. After changing `.env`, stop and restart the app; it is read at start-up.
5. If a secret key is ever committed or shared, rotate it in Supabase at once.

## Check before every build
    powershell -ExecutionPolicy Bypass -File scripts\check_env.ps1

## Lines to confirm in `.gitignore`
    .env
    build/
