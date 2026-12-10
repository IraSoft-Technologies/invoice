-- ============================================================================
-- IraSoft Technologies — Custom GST Invoice & Billing App
-- Supabase PostgreSQL Schema with Shared Company Workspace & Strict RBAC
--
-- How to run on a fresh Supabase project:
--   1. Open Supabase Dashboard -> SQL Editor -> New Query
--   2. Paste this entire file and click Run
--   3. Create your first Admin user in Authentication -> Users -> Add user
--      (auto-confirm enabled), then run the bootstrap INSERT at the bottom:
--        INSERT INTO public.user_profiles (id, email, full_name, role, is_active)
--        SELECT id, email, 'Administrator', 'admin', true
--        FROM auth.users WHERE email = 'your-admin@irasofttech.in'
--        ON CONFLICT (id) DO UPDATE SET role = 'admin', is_active = true;
--   4. In Authentication -> Sign In / Providers -> User Signups,
--      turn OFF "Allow new users to sign up" so only Admins can create accounts.
-- ============================================================================

CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- Private schema (NOT exposed via PostgREST / Data API) for SECURITY DEFINER helpers
CREATE SCHEMA IF NOT EXISTS private;
REVOKE ALL ON SCHEMA private FROM PUBLIC, anon, authenticated;

-- ----------------------------------------------------------------------------
-- Shared trigger function to maintain updated_at
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.set_updated_at()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$;

-- ----------------------------------------------------------------------------
-- 1. User Profiles & RBAC Roles (Admin-provisioned allowlist)
--    Roles:
--      admin      - Full access: team management, company settings, all docs, payments, delete
--      staff      - Billing operations: create/edit clients, products, invoices/quotes/CNs, payments
--      accountant - Read all + record/update payments & export GST/sales reports
--      viewer     - Read-only access to dashboard, documents, PDF/print & reports
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.user_profiles (
  id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  email text NOT NULL,
  full_name text NOT NULL DEFAULT '',
  role text NOT NULL DEFAULT 'viewer'
    CONSTRAINT user_profiles_role_check CHECK (role = ANY (ARRAY['admin'::text, 'staff'::text, 'accountant'::text, 'viewer'::text])),
  is_active boolean NOT NULL DEFAULT true,
  created_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_user_profiles_role_active
  ON public.user_profiles (role, is_active);

CREATE INDEX IF NOT EXISTS idx_user_profiles_created_by
  ON public.user_profiles (created_by);

-- SECURITY DEFINER role lookup helper in non-exposed private schema.
-- Always reads DB state dynamically; never trusts client-mutable user_metadata.
CREATE OR REPLACE FUNCTION private.get_my_role()
RETURNS text
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT up.role
  FROM public.user_profiles up
  WHERE up.id = (select auth.uid())
    AND up.is_active = true
  LIMIT 1;
$$;

REVOKE ALL ON FUNCTION private.get_my_role() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.get_my_role() TO authenticated;

-- ----------------------------------------------------------------------------
-- 2. Company Settings (Singleton workspace configuration row id = 1)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.company_settings (
  id integer PRIMARY KEY DEFAULT 1
    CONSTRAINT company_settings_singleton_chk CHECK (id = 1),
  user_id uuid DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  company_name text NOT NULL DEFAULT 'IraSoft Technologies',
  address text NOT NULL DEFAULT '',
  phone text NOT NULL DEFAULT '',
  email text NOT NULL DEFAULT '',
  website text NOT NULL DEFAULT 'irasofttech.in',
  gstin text NOT NULL DEFAULT 'Not Registered',
  pan text NOT NULL DEFAULT '',
  state_code text NOT NULL DEFAULT '37',
  state_name text NOT NULL DEFAULT 'Andhra Pradesh',
  bank_account_name text NOT NULL DEFAULT 'IraSoft Technologies',
  bank_account_number text NOT NULL DEFAULT '',
  bank_ifsc text NOT NULL DEFAULT '',
  bank_name text NOT NULL DEFAULT '',
  bank_branch text NOT NULL DEFAULT '',
  upi_id text NOT NULL DEFAULT '',
  logo_data_url text NOT NULL DEFAULT '',
  primary_color text NOT NULL DEFAULT '#1E3A8A',
  secondary_color text NOT NULL DEFAULT '#0D9488',
  invoice_format text NOT NULL DEFAULT 'IRA/{FY}/{SEQ:4}',
  quotation_format text NOT NULL DEFAULT 'QTN/{FY}/{SEQ:4}',
  credit_note_format text NOT NULL DEFAULT 'CN/{FY}/{SEQ:4}',
  fy_start_month integer NOT NULL DEFAULT 4 CHECK (fy_start_month BETWEEN 1 AND 12),
  default_gst_rate numeric(5,2) NOT NULL DEFAULT 18 CHECK (default_gst_rate BETWEEN 0 AND 100),
  default_payment_terms_days integer NOT NULL DEFAULT 15 CHECK (default_payment_terms_days >= 0),
  round_off_enabled boolean NOT NULL DEFAULT true,
  authorized_signatory text NOT NULL DEFAULT 'Authorized Signatory',
  default_notes text NOT NULL DEFAULT '',
  default_terms text NOT NULL DEFAULT '',
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_company_settings_user_id
  ON public.company_settings (user_id);

-- ----------------------------------------------------------------------------
-- 3. Clients (Shared company customer directory; user_id tracks creator/editor)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.clients (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  name text NOT NULL,
  company text NOT NULL DEFAULT '',
  billing_address text NOT NULL DEFAULT '',
  shipping_address text NOT NULL DEFAULT '',
  same_as_billing boolean NOT NULL DEFAULT true,
  gstin text NOT NULL DEFAULT 'Not Registered',
  state_code text NOT NULL DEFAULT '37',
  state_name text NOT NULL DEFAULT 'Andhra Pradesh',
  email text NOT NULL DEFAULT '',
  phone text NOT NULL DEFAULT '',
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_clients_user
  ON public.clients (user_id, created_at DESC);

-- ----------------------------------------------------------------------------
-- 4. Products & Services Catalog
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.products (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  name text NOT NULL,
  description text NOT NULL DEFAULT '',
  hsn_sac text NOT NULL DEFAULT '',
  unit text NOT NULL DEFAULT 'Nos',
  rate numeric(14,2) NOT NULL DEFAULT 0 CHECK (rate >= 0),
  gst_rate numeric(5,2) NOT NULL DEFAULT 18 CHECK (gst_rate BETWEEN 0 AND 100),
  kind text NOT NULL DEFAULT 'Service' CHECK (kind IN ('Service', 'Product')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_products_user
  ON public.products (user_id, name);

-- ----------------------------------------------------------------------------
-- 5. Billing Documents (Tax Invoices, Quotations/Proformas, Credit Notes)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.documents (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  doc_type text NOT NULL CHECK (doc_type IN ('invoice', 'quotation', 'credit_note')),
  subtype text NOT NULL DEFAULT 'Tax Invoice',
  doc_number text NOT NULL,
  doc_date date NOT NULL,
  payment_terms_days integer,
  due_date date NOT NULL,
  status text NOT NULL DEFAULT 'draft',
  client_id uuid REFERENCES public.clients(id) ON DELETE SET NULL,
  client_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb,
  place_of_supply_code text NOT NULL DEFAULT '37',
  place_of_supply_name text NOT NULL DEFAULT 'Andhra Pradesh',
  round_off_enabled boolean NOT NULL DEFAULT true,
  notes text NOT NULL DEFAULT '',
  terms text NOT NULL DEFAULT '',
  linked_invoice_id uuid REFERENCES public.documents(id) ON DELETE SET NULL,
  linked_invoice_number text NOT NULL DEFAULT '',
  credit_reason text NOT NULL DEFAULT '',
  converted_invoice_id uuid REFERENCES public.documents(id) ON DELETE SET NULL,
  converted_invoice_number text NOT NULL DEFAULT '',
  items jsonb NOT NULL DEFAULT '[]'::jsonb,
  grand_total numeric(14,2) NOT NULL DEFAULT 0 CHECK (grand_total >= 0),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE UNIQUE INDEX IF NOT EXISTS idx_documents_docnum_unique
  ON public.documents (lower(btrim(doc_number)));

CREATE INDEX IF NOT EXISTS idx_documents_user_type_date
  ON public.documents (user_id, doc_type, doc_date DESC);

CREATE INDEX IF NOT EXISTS idx_documents_client_id
  ON public.documents (client_id);

CREATE INDEX IF NOT EXISTS idx_documents_linked_invoice_id
  ON public.documents (linked_invoice_id);

CREATE INDEX IF NOT EXISTS idx_documents_converted_invoice_id
  ON public.documents (converted_invoice_id);

-- ----------------------------------------------------------------------------
-- 6. Payments (Partial / Full Invoice Settlements)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.payments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  invoice_id uuid NOT NULL REFERENCES public.documents(id) ON DELETE CASCADE,
  payment_date date NOT NULL,
  amount numeric(14,2) NOT NULL CHECK (amount > 0),
  mode text NOT NULL DEFAULT 'UPI',
  reference text NOT NULL DEFAULT '',
  notes text NOT NULL DEFAULT '',
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_payments_invoice_id
  ON public.payments (invoice_id);

CREATE INDEX IF NOT EXISTS idx_payments_user_inv
  ON public.payments (user_id, invoice_id, payment_date DESC);

-- ----------------------------------------------------------------------------
-- 7. Financial-Year Document Counters (Workspace-wide sequences)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.doc_counters (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  doc_type text NOT NULL CHECK (doc_type IN ('invoice', 'quotation', 'credit_note')),
  fy_key text NOT NULL,
  last_seq integer NOT NULL DEFAULT 0 CHECK (last_seq >= 0),
  CONSTRAINT doc_counters_workspace_unique UNIQUE (doc_type, fy_key)
);

CREATE INDEX IF NOT EXISTS idx_doc_counters_user_id
  ON public.doc_counters (user_id);

-- ----------------------------------------------------------------------------
-- 8. Business Expenses & Input GST (ITC Tracking for GSTR-3B & P&L)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.expenses (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  expense_date date NOT NULL,
  vendor_name text NOT NULL,
  vendor_gstin text NOT NULL DEFAULT 'Not Registered',
  bill_number text NOT NULL DEFAULT '',
  category text NOT NULL DEFAULT 'Other',
  gst_type text NOT NULL DEFAULT 'nongst' CHECK (gst_type IN ('intra', 'inter', 'nongst')),
  place_of_supply_code text NOT NULL DEFAULT '37',
  place_of_supply_name text NOT NULL DEFAULT 'Andhra Pradesh',
  taxable_amount numeric(14,2) NOT NULL DEFAULT 0 CHECK (taxable_amount >= 0),
  gst_rate numeric(5,2) NOT NULL DEFAULT 0 CHECK (gst_rate BETWEEN 0 AND 100),
  cgst_amount numeric(14,2) NOT NULL DEFAULT 0 CHECK (cgst_amount >= 0),
  sgst_amount numeric(14,2) NOT NULL DEFAULT 0 CHECK (sgst_amount >= 0),
  igst_amount numeric(14,2) NOT NULL DEFAULT 0 CHECK (igst_amount >= 0),
  total_amount numeric(14,2) NOT NULL DEFAULT 0 CHECK (total_amount >= 0),
  itc_eligible boolean NOT NULL DEFAULT false,
  payment_mode text NOT NULL DEFAULT 'UPI',
  reference text NOT NULL DEFAULT '',
  notes text NOT NULL DEFAULT '',
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_expenses_user_date
  ON public.expenses (user_id, expense_date DESC);

CREATE INDEX IF NOT EXISTS idx_expenses_date
  ON public.expenses (expense_date DESC);

-- ----------------------------------------------------------------------------
-- Updated_at Triggers
-- ----------------------------------------------------------------------------
DROP TRIGGER IF EXISTS trg_user_profiles_updated_at ON public.user_profiles;
CREATE TRIGGER trg_user_profiles_updated_at
  BEFORE UPDATE ON public.user_profiles
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

DROP TRIGGER IF EXISTS trg_company_settings_updated_at ON public.company_settings;
CREATE TRIGGER trg_company_settings_updated_at
  BEFORE UPDATE ON public.company_settings
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

DROP TRIGGER IF EXISTS trg_clients_updated_at ON public.clients;
CREATE TRIGGER trg_clients_updated_at
  BEFORE UPDATE ON public.clients
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

DROP TRIGGER IF EXISTS trg_products_updated_at ON public.products;
CREATE TRIGGER trg_products_updated_at
  BEFORE UPDATE ON public.products
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

DROP TRIGGER IF EXISTS trg_documents_updated_at ON public.documents;
CREATE TRIGGER trg_documents_updated_at
  BEFORE UPDATE ON public.documents
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

DROP TRIGGER IF EXISTS trg_expenses_updated_at ON public.expenses;
CREATE TRIGGER trg_expenses_updated_at
  BEFORE UPDATE ON public.expenses
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- ----------------------------------------------------------------------------
-- Least-Privilege Grants & Row-Level Security (RLS)
-- ----------------------------------------------------------------------------
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC, anon;
GRANT SELECT ON public.user_profiles TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON
  public.company_settings,
  public.clients,
  public.products,
  public.documents,
  public.payments,
  public.doc_counters,
  public.expenses
TO authenticated;

ALTER TABLE public.user_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.company_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.clients ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.products ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.documents ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.payments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.doc_counters ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.expenses ENABLE ROW LEVEL SECURITY;

-- user_profiles: own profile readable by user; admins can read all.
-- No client-side INSERT/UPDATE/DELETE policies (managed strictly via admin-users Edge Function).
DROP POLICY IF EXISTS "Users read own profile or admin reads all" ON public.user_profiles;
CREATE POLICY "Users read own profile or admin reads all"
  ON public.user_profiles FOR SELECT TO authenticated
  USING ((select auth.uid()) = id OR (select private.get_my_role()) = 'admin');

-- company_settings: active provisioned users read; admin-only write
DROP POLICY IF EXISTS "RBAC read company_settings" ON public.company_settings;
CREATE POLICY "RBAC read company_settings"
  ON public.company_settings FOR SELECT TO authenticated
  USING ((select private.get_my_role()) = ANY (ARRAY['admin'::text, 'staff'::text, 'accountant'::text, 'viewer'::text]));

DROP POLICY IF EXISTS "RBAC admin insert company_settings" ON public.company_settings;
CREATE POLICY "RBAC admin insert company_settings"
  ON public.company_settings FOR INSERT TO authenticated
  WITH CHECK ((select private.get_my_role()) = 'admin');

DROP POLICY IF EXISTS "RBAC admin update company_settings" ON public.company_settings;
CREATE POLICY "RBAC admin update company_settings"
  ON public.company_settings FOR UPDATE TO authenticated
  USING ((select private.get_my_role()) = 'admin')
  WITH CHECK ((select private.get_my_role()) = 'admin');

DROP POLICY IF EXISTS "RBAC admin delete company_settings" ON public.company_settings;
CREATE POLICY "RBAC admin delete company_settings"
  ON public.company_settings FOR DELETE TO authenticated
  USING ((select private.get_my_role()) = 'admin');

-- clients: active users read; admin/staff insert & update; admin-only delete
DROP POLICY IF EXISTS "RBAC read clients" ON public.clients;
CREATE POLICY "RBAC read clients"
  ON public.clients FOR SELECT TO authenticated
  USING ((select private.get_my_role()) = ANY (ARRAY['admin'::text, 'staff'::text, 'accountant'::text, 'viewer'::text]));

DROP POLICY IF EXISTS "RBAC write clients" ON public.clients;
CREATE POLICY "RBAC write clients"
  ON public.clients FOR INSERT TO authenticated
  WITH CHECK ((select private.get_my_role()) = ANY (ARRAY['admin'::text, 'staff'::text]));

DROP POLICY IF EXISTS "RBAC update clients" ON public.clients;
CREATE POLICY "RBAC update clients"
  ON public.clients FOR UPDATE TO authenticated
  USING ((select private.get_my_role()) = ANY (ARRAY['admin'::text, 'staff'::text]))
  WITH CHECK ((select private.get_my_role()) = ANY (ARRAY['admin'::text, 'staff'::text]));

DROP POLICY IF EXISTS "RBAC admin delete clients" ON public.clients;
CREATE POLICY "RBAC admin delete clients"
  ON public.clients FOR DELETE TO authenticated
  USING ((select private.get_my_role()) = 'admin');

-- products: active users read; admin/staff insert & update; admin-only delete
DROP POLICY IF EXISTS "RBAC read products" ON public.products;
CREATE POLICY "RBAC read products"
  ON public.products FOR SELECT TO authenticated
  USING ((select private.get_my_role()) = ANY (ARRAY['admin'::text, 'staff'::text, 'accountant'::text, 'viewer'::text]));

DROP POLICY IF EXISTS "RBAC write products" ON public.products;
CREATE POLICY "RBAC write products"
  ON public.products FOR INSERT TO authenticated
  WITH CHECK ((select private.get_my_role()) = ANY (ARRAY['admin'::text, 'staff'::text]));

DROP POLICY IF EXISTS "RBAC update products" ON public.products;
CREATE POLICY "RBAC update products"
  ON public.products FOR UPDATE TO authenticated
  USING ((select private.get_my_role()) = ANY (ARRAY['admin'::text, 'staff'::text]))
  WITH CHECK ((select private.get_my_role()) = ANY (ARRAY['admin'::text, 'staff'::text]));

DROP POLICY IF EXISTS "RBAC admin delete products" ON public.products;
CREATE POLICY "RBAC admin delete products"
  ON public.products FOR DELETE TO authenticated
  USING ((select private.get_my_role()) = 'admin');

-- documents: active users read; admin/staff insert & update; admin-only delete
DROP POLICY IF EXISTS "RBAC read documents" ON public.documents;
CREATE POLICY "RBAC read documents"
  ON public.documents FOR SELECT TO authenticated
  USING ((select private.get_my_role()) = ANY (ARRAY['admin'::text, 'staff'::text, 'accountant'::text, 'viewer'::text]));

DROP POLICY IF EXISTS "RBAC write documents" ON public.documents;
CREATE POLICY "RBAC write documents"
  ON public.documents FOR INSERT TO authenticated
  WITH CHECK ((select private.get_my_role()) = ANY (ARRAY['admin'::text, 'staff'::text]));

DROP POLICY IF EXISTS "RBAC update documents" ON public.documents;
CREATE POLICY "RBAC update documents"
  ON public.documents FOR UPDATE TO authenticated
  USING ((select private.get_my_role()) = ANY (ARRAY['admin'::text, 'staff'::text]))
  WITH CHECK ((select private.get_my_role()) = ANY (ARRAY['admin'::text, 'staff'::text]));

DROP POLICY IF EXISTS "RBAC admin delete documents" ON public.documents;
CREATE POLICY "RBAC admin delete documents"
  ON public.documents FOR DELETE TO authenticated
  USING ((select private.get_my_role()) = 'admin');

-- payments: active users read; admin/staff/accountant insert & update; admin-only delete
DROP POLICY IF EXISTS "RBAC read payments" ON public.payments;
CREATE POLICY "RBAC read payments"
  ON public.payments FOR SELECT TO authenticated
  USING ((select private.get_my_role()) = ANY (ARRAY['admin'::text, 'staff'::text, 'accountant'::text, 'viewer'::text]));

DROP POLICY IF EXISTS "RBAC write payments" ON public.payments;
CREATE POLICY "RBAC write payments"
  ON public.payments FOR INSERT TO authenticated
  WITH CHECK ((select private.get_my_role()) = ANY (ARRAY['admin'::text, 'staff'::text, 'accountant'::text]));

DROP POLICY IF EXISTS "RBAC update payments" ON public.payments;
CREATE POLICY "RBAC update payments"
  ON public.payments FOR UPDATE TO authenticated
  USING ((select private.get_my_role()) = ANY (ARRAY['admin'::text, 'staff'::text, 'accountant'::text]))
  WITH CHECK ((select private.get_my_role()) = ANY (ARRAY['admin'::text, 'staff'::text, 'accountant'::text]));

DROP POLICY IF EXISTS "RBAC admin delete payments" ON public.payments;
CREATE POLICY "RBAC admin delete payments"
  ON public.payments FOR DELETE TO authenticated
  USING ((select private.get_my_role()) = 'admin');

-- doc_counters: active users read; admin/staff insert & update; admin-only delete
DROP POLICY IF EXISTS "RBAC read doc_counters" ON public.doc_counters;
CREATE POLICY "RBAC read doc_counters"
  ON public.doc_counters FOR SELECT TO authenticated
  USING ((select private.get_my_role()) = ANY (ARRAY['admin'::text, 'staff'::text, 'accountant'::text, 'viewer'::text]));

DROP POLICY IF EXISTS "RBAC write doc_counters" ON public.doc_counters;
CREATE POLICY "RBAC write doc_counters"
  ON public.doc_counters FOR INSERT TO authenticated
  WITH CHECK ((select private.get_my_role()) = ANY (ARRAY['admin'::text, 'staff'::text]));

DROP POLICY IF EXISTS "RBAC update doc_counters" ON public.doc_counters;
CREATE POLICY "RBAC update doc_counters"
  ON public.doc_counters FOR UPDATE TO authenticated
  USING ((select private.get_my_role()) = ANY (ARRAY['admin'::text, 'staff'::text]))
  WITH CHECK ((select private.get_my_role()) = ANY (ARRAY['admin'::text, 'staff'::text]));

DROP POLICY IF EXISTS "RBAC admin delete doc_counters" ON public.doc_counters;
CREATE POLICY "RBAC admin delete doc_counters"
  ON public.doc_counters FOR DELETE TO authenticated
  USING ((select private.get_my_role()) = 'admin');

-- expenses: active users read; admin/staff/accountant insert & update; admin-only delete
DROP POLICY IF EXISTS "RBAC read expenses" ON public.expenses;
CREATE POLICY "RBAC read expenses"
  ON public.expenses FOR SELECT TO authenticated
  USING ((select private.get_my_role()) = ANY (ARRAY['admin'::text, 'staff'::text, 'accountant'::text, 'viewer'::text]));

DROP POLICY IF EXISTS "RBAC write expenses" ON public.expenses;
CREATE POLICY "RBAC write expenses"
  ON public.expenses FOR INSERT TO authenticated
  WITH CHECK ((select private.get_my_role()) = ANY (ARRAY['admin'::text, 'staff'::text, 'accountant'::text]));

DROP POLICY IF EXISTS "RBAC update expenses" ON public.expenses;
CREATE POLICY "RBAC update expenses"
  ON public.expenses FOR UPDATE TO authenticated
  USING ((select private.get_my_role()) = ANY (ARRAY['admin'::text, 'staff'::text, 'accountant'::text]))
  WITH CHECK ((select private.get_my_role()) = ANY (ARRAY['admin'::text, 'staff'::text, 'accountant'::text]));

DROP POLICY IF EXISTS "RBAC admin delete expenses" ON public.expenses;
CREATE POLICY "RBAC admin delete expenses"
  ON public.expenses FOR DELETE TO authenticated
  USING ((select private.get_my_role()) = 'admin');

-- Refresh PostgREST schema cache immediately
NOTIFY pgrst, 'reload schema';
