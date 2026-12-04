# invoice

Custom GST Invoicing & Billing web application for **IraSoft Technologies** (`billing.irasofttech.in`), powered by static HTML/JS + **Supabase** (PostgreSQL, Email/Password Auth, Row-Level Security) and deployable free on **Cloudflare Pages**.

## Files
- `index.html` — Complete self-contained responsive billing application (Dashboard, Clients, Products/Services, Invoices, Quotations/Proforma, Credit Notes, Payments, GST Reports, A4 PDF/Print & UPI QR).
- `config.js` — Supabase Project URL and public publishable key.
- `supabase-schema.sql` — PostgreSQL schema, indexes, triggers, and RLS policies.

## Deployment (Cloudflare Pages)
1. Push repository to GitHub (`main` branch).
2. In Cloudflare Dashboard → **Workers & Pages → Create → Pages → Connect to Git**, select this repository.
3. Leave **Build command** blank and set **Build output directory** to `/`.
4. Add custom domain `billing.irasofttech.in` (CNAME `billing` → `<project>.pages.dev`).
