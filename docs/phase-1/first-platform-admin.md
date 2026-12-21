# Making the first Platform Super Admin (one time only)

Nobody can give the Platform Super Admin role from the app: only an existing
Super Admin can, and there isn't one yet. So the very first one (the Product
Owner) is set up once, by hand, in the Supabase dashboard of **hello-zen-dev**.

## 1. Point Supabase's emails at the app

Authentication → **URL Configuration**:

- **Site URL**: `http://localhost:5173` (the app on your own computer, for now).
- **Redirect URLs**: add `http://localhost:5173` and `http://localhost:5173/**`.

Invite and "forgot password" links open this address.

## 2. Create your own login

Authentication → **Users** → **Add user** → **Create new user**:

- Email: your email address.
- Password: choose a strong one (type it there only; never share it).
- Tick **Auto Confirm User**.

## 3. Give that login the Super Admin role

SQL Editor → **New query**. Paste this, put your email between the quotes, and click **Run**:

```sql
insert into public.assignments (user_id, role_id, scope_level)
select id, 'platform_super_admin', 'platform'
from auth.users
where email = 'YOUR-EMAIL-HERE';
```

It should say **"Success. 1 row affected"** (or "1 rows"). If it says 0 rows,
the email does not match the login from step 2.

## 4. Sign in and set up two-step login

1. On your computer, in the project folder: `npm run dev`, then open http://localhost:5173.
2. Sign in with the email and password from step 2.
3. The app asks you to set up **two-step login**: scan the QR code with an
   authenticator app on your phone (Google Authenticator, Microsoft
   Authenticator, …) and type the 6-digit code.
4. You land on **My workplaces** showing **Hello-Zen platform**.

From now on, every sign-in asks for the code from your phone.
