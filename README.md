# invoice

Custom GST Invoicing & Billing web application for **IraSoft Technologies** (`billing.irasofttech.in`), powered by static HTML/JS + **Supabase** (PostgreSQL, Invite-Only Email/Password Auth, RBAC Row-Level Security, Edge Functions) and deployable free on **Cloudflare Pages**.

## Files
- `index.html` — Complete self-contained responsive billing application (Dashboard P&L & Net GST summary, Clients, Products/Services, Invoices, Quotations/Proforma, Credit Notes, Payments, Expenses & Input GST/ITC, GSTR-1 & GSTR-3B Reports + Excel/CSV exports, A4 PDF/Print, UPI QR, and Admin **Team & Access** RBAC portal).
- `logo.png`, `favicon.png`, `favicon.ico` — Official **IraSoft Technologies** logo and browser/mobile favicons.
- `config.js` — Supabase Project URL and public publishable key.
- `supabase-schema.sql` — PostgreSQL schema with `public.user_profiles`, `private.get_my_role()`, singleton `company_settings`, `clients`, `products`, `documents`, `payments`, `expenses`, `doc_counters`, indexes, triggers, and RBAC RLS policies.
- `supabase/functions/admin-users/index.ts` — Admin-only Edge Function (`verify_jwt: true`) to create, edit roles/active status, reset passwords, and delete users.
- `supabase/functions/send-document-email/index.ts` — Automated transactional email Edge Function (`verify_jwt: true`, Resend API + attached PDF) that automatically emails confirmed invoices and quotations/proformas to clients.

## Automated Confirmation Emails (Resend)
- Confirming an Invoice (`Issued / Sent` or `Confirm & Send`), confirming a Quotation (`Sent` / `Accepted`), or converting a Quotation to an Invoice automatically emails the client a branded HTML summary + attached A4 PDF via `send-document-email`.
- Set `RESEND_API_KEY` (and optionally `EMAIL_FROM`, e.g. `IraSoft Technologies <billing@irasofttech.in>`) under **Supabase Dashboard → Edge Functions → Secrets**.

## Access Control & RBAC Roles
- Public signup is disabled in the UI and gated at the database layer via `public.user_profiles` allowlist + PostgreSQL RLS.
- Only **Admin** users can provision new team members, assign roles (`admin`, `staff`, `accountant`, `viewer`), reset passwords, or manage company settings & deletions.

## Deployment (Cloudflare Pages)
1. Push repository to GitHub (`main` branch).
2. In Cloudflare Dashboard → **Workers & Pages → Create → Pages → Connect to Git**, select this repository.
3. Leave **Build command** blank and set **Build output directory** to `/`.
4. Add custom domain `billing.irasofttech.in` (CNAME `billing` → `<project>.pages.dev`).
5. In Supabase Dashboard → **Authentication → Sign In / Providers → User Signups**, toggle **Allow new users to sign up** OFF so self-registration is also blocked at the Auth API.
