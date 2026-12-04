-- ============================================================================
-- IraSoft Technologies — GST Invoicing & Billing Schema for Supabase (PostgreSQL)
-- Run this entire script once in: Supabase Dashboard -> SQL Editor -> New Query
-- ============================================================================

CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- 1. Automatic updated_at trigger helper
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

-- 2. Company Settings (1 row per authenticated user)
CREATE TABLE IF NOT EXISTS public.company_settings (
  user_id uuid PRIMARY KEY DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE CASCADE,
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
  fy_start_month int NOT NULL DEFAULT 4 CHECK (fy_start_month BETWEEN 1 AND 12),
  default_gst_rate numeric(5,2) NOT NULL DEFAULT 18 CHECK (default_gst_rate BETWEEN 0 AND 100),
  default_payment_terms_days int NOT NULL DEFAULT 15 CHECK (default_payment_terms_days >= 0),
  round_off_enabled boolean NOT NULL DEFAULT true,
  authorized_signatory text NOT NULL DEFAULT 'Authorized Signatory',
  default_notes text NOT NULL DEFAULT '',
  default_terms text NOT NULL DEFAULT '',
  updated_at timestamptz NOT NULL DEFAULT now()
);

DROP TRIGGER IF EXISTS trg_company_settings_updated_at ON public.company_settings;
CREATE TRIGGER trg_company_settings_updated_at
  BEFORE UPDATE ON public.company_settings
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- 3. Clients Directory
CREATE TABLE IF NOT EXISTS public.clients (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE CASCADE,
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

CREATE INDEX IF NOT EXISTS idx_clients_user ON public.clients (user_id, created_at DESC);

DROP TRIGGER IF EXISTS trg_clients_updated_at ON public.clients;
CREATE TRIGGER trg_clients_updated_at
  BEFORE UPDATE ON public.clients
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- 4. Products & Services Catalog
CREATE TABLE IF NOT EXISTS public.products (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE CASCADE,
  name text NOT NULL,
  description text NOT NULL DEFAULT '',
  hsn_sac text NOT NULL DEFAULT '',
  unit text NOT NULL DEFAULT 'Nos',
  rate numeric(12,2) NOT NULL DEFAULT 0 CHECK (rate >= 0),
  gst_rate numeric(5,2) NOT NULL DEFAULT 18 CHECK (gst_rate BETWEEN 0 AND 100),
  kind text NOT NULL DEFAULT 'Service' CHECK (kind IN ('Service', 'Product')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_products_user ON public.products (user_id, name);

DROP TRIGGER IF EXISTS trg_products_updated_at ON public.products;
CREATE TRIGGER trg_products_updated_at
  BEFORE UPDATE ON public.products
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- 5. Documents (Tax Invoices, Quotations/Proforma, Credit Notes)
CREATE TABLE IF NOT EXISTS public.documents (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE CASCADE,
  doc_type text NOT NULL CHECK (doc_type IN ('invoice', 'quotation', 'credit_note')),
  subtype text NOT NULL DEFAULT 'Tax Invoice',
  doc_number text NOT NULL,
  doc_date date NOT NULL,
  payment_terms_days int,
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

CREATE UNIQUE INDEX IF NOT EXISTS idx_documents_user_docnum_unique
  ON public.documents (user_id, lower(btrim(doc_number)));
CREATE INDEX IF NOT EXISTS idx_documents_user_type_date
  ON public.documents (user_id, doc_type, doc_date DESC);
CREATE INDEX IF NOT EXISTS idx_documents_client_id
  ON public.documents (client_id);
CREATE INDEX IF NOT EXISTS idx_documents_linked_invoice_id
  ON public.documents (linked_invoice_id);
CREATE INDEX IF NOT EXISTS idx_documents_converted_invoice_id
  ON public.documents (converted_invoice_id);

DROP TRIGGER IF EXISTS trg_documents_updated_at ON public.documents;
CREATE TRIGGER trg_documents_updated_at
  BEFORE UPDATE ON public.documents
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- 6. Payments Ledger
CREATE TABLE IF NOT EXISTS public.payments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE CASCADE,
  invoice_id uuid NOT NULL REFERENCES public.documents(id) ON DELETE CASCADE,
  payment_date date NOT NULL,
  amount numeric(14,2) NOT NULL CHECK (amount > 0),
  mode text NOT NULL DEFAULT 'UPI',
  reference text NOT NULL DEFAULT '',
  notes text NOT NULL DEFAULT '',
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_payments_user_inv
  ON public.payments (user_id, invoice_id, payment_date DESC);
CREATE INDEX IF NOT EXISTS idx_payments_invoice_id
  ON public.payments (invoice_id);

-- 7. Financial-Year Auto-Increment Counters
CREATE TABLE IF NOT EXISTS public.doc_counters (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE CASCADE,
  doc_type text NOT NULL CHECK (doc_type IN ('invoice', 'quotation', 'credit_note')),
  fy_key text NOT NULL,
  last_seq int NOT NULL DEFAULT 0 CHECK (last_seq >= 0),
  UNIQUE (user_id, doc_type, fy_key)
);

-- 8. Row-Level Security (RLS) Policies
ALTER TABLE public.company_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.clients ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.products ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.documents ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.payments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.doc_counters ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users manage own company_settings" ON public.company_settings;
CREATE POLICY "Users manage own company_settings"
  ON public.company_settings FOR ALL TO authenticated
  USING ((select auth.uid()) = user_id)
  WITH CHECK ((select auth.uid()) = user_id);

DROP POLICY IF EXISTS "Users manage own clients" ON public.clients;
CREATE POLICY "Users manage own clients"
  ON public.clients FOR ALL TO authenticated
  USING ((select auth.uid()) = user_id)
  WITH CHECK ((select auth.uid()) = user_id);

DROP POLICY IF EXISTS "Users manage own products" ON public.products;
CREATE POLICY "Users manage own products"
  ON public.products FOR ALL TO authenticated
  USING ((select auth.uid()) = user_id)
  WITH CHECK ((select auth.uid()) = user_id);

DROP POLICY IF EXISTS "Users manage own documents" ON public.documents;
CREATE POLICY "Users manage own documents"
  ON public.documents FOR ALL TO authenticated
  USING ((select auth.uid()) = user_id)
  WITH CHECK ((select auth.uid()) = user_id);

DROP POLICY IF EXISTS "Users manage own payments" ON public.payments;
CREATE POLICY "Users manage own payments"
  ON public.payments FOR ALL TO authenticated
  USING ((select auth.uid()) = user_id)
  WITH CHECK ((select auth.uid()) = user_id);

DROP POLICY IF EXISTS "Users manage own doc_counters" ON public.doc_counters;
CREATE POLICY "Users manage own doc_counters"
  ON public.doc_counters FOR ALL TO authenticated
  USING ((select auth.uid()) = user_id)
  WITH CHECK ((select auth.uid()) = user_id);

-- 9. Grants & PostgREST schema cache reload
GRANT USAGE ON SCHEMA public TO anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.company_settings, public.clients, public.products, public.documents, public.payments, public.doc_counters TO authenticated;
NOTIFY pgrst, 'reload schema';
