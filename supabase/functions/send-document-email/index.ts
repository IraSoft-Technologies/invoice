import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";

const CORS_HEADERS: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const EMAIL_RE = /^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/;
const UPI_RE = /^[a-zA-Z0-9.\-_]{2,256}@[a-zA-Z0-9]{2,64}$/;
const HEX_RE = /^#[0-9A-Fa-f]{6}$/;

function jsonResponse(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...CORS_HEADERS, "Content-Type": "application/json" },
  });
}

function round2(n: unknown): number {
  const num = Number(n);
  return Number.isFinite(num) ? Math.round((num + Number.EPSILON) * 100) / 100 : 0;
}

function escHtml(v: unknown): string {
  return String(v ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

function formatIndianNumber(val: unknown, decimals = 2): string {
  const num = Number(val);
  const safe = Number.isFinite(num) ? num : 0;
  const neg = safe < 0;
  const fixed = Math.abs(safe).toFixed(decimals);
  const parts = fixed.split(".");
  let intPart = parts[0];
  const decPart = parts[1];
  if (intPart.length > 3) {
    const last3 = intPart.slice(-3);
    const rest = intPart.slice(0, -3).replace(/\B(?=(\d{2})+(?!\d))/g, ",");
    intPart = `${rest},${last3}`;
  }
  return (neg ? "-" : "") + intPart + (decimals > 0 ? `.${decPart}` : "");
}

function formatINR(val: unknown, decimals = 2): string {
  const num = Number(val);
  const safe = Number.isFinite(num) ? num : 0;
  return `${safe < 0 ? "-" : ""}₹${formatIndianNumber(Math.abs(safe), decimals)}`;
}

function formatDateIN(iso: unknown): string {
  const s = String(iso || "");
  const m = s.match(/^(\d{4})-(\d{2})-(\d{2})/);
  if (!m) return s || "—";
  const months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
  const idx = Number(m[2]) - 1;
  return `${m[3]} ${months[idx] || m[2]} ${m[1]}`;
}

function amountInWords(amount: unknown): string {
  const num = round2(Math.max(0, Number(amount) || 0));
  const rupees = Math.floor(num);
  const paise = Math.round((num - rupees) * 100);
  const ones = [
    "", "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine",
    "Ten", "Eleven", "Twelve", "Thirteen", "Fourteen", "Fifteen", "Sixteen", "Seventeen", "Eighteen", "Nineteen",
  ];
  const tens = ["", "", "Twenty", "Thirty", "Forty", "Fifty", "Sixty", "Seventy", "Eighty", "Ninety"];
  const twoDigits = (n: number): string =>
    n === 0 ? "" : n < 20 ? ones[n] : tens[Math.floor(n / 10)] + (n % 10 ? ` ${ones[n % 10]}` : "");
  const threeDigits = (n: number): string => {
    if (n === 0) return "";
    const h = Math.floor(n / 100);
    const r = n % 100;
    return (h ? `${ones[h]} Hundred${r ? " " : ""}` : "") + twoDigits(r);
  };
  const convertInt = (n: number): string => {
    if (n === 0) return "Zero";
    const parts: string[] = [];
    const arab = Math.floor(n / 1_000_000_000);
    n %= 1_000_000_000;
    const crore = Math.floor(n / 10_000_000);
    n %= 10_000_000;
    const lakh = Math.floor(n / 100_000);
    n %= 100_000;
    const thousand = Math.floor(n / 1_000);
    const rem = n % 1_000;
    if (arab) parts.push(`${convertInt(arab)} Arab`);
    if (crore) parts.push(`${twoDigits(crore)} Crore`);
    if (lakh) parts.push(`${twoDigits(lakh)} Lakh`);
    if (thousand) parts.push(`${twoDigits(thousand)} Thousand`);
    if (rem) parts.push(threeDigits(rem));
    return parts.join(" ").trim();
  };
  let out = `Rupees ${convertInt(rupees)}`;
  if (paise > 0) out += ` and ${twoDigits(paise)} Paise`;
  return `${out} Only`;
}

interface LineItem {
  description?: string;
  hsnSac?: string;
  qty?: number;
  unit?: string;
  rate?: number;
  discountType?: string;
  discountValue?: number;
  gstRate?: number;
}

function computeTotals(doc: Record<string, unknown>, compStateCode: string, paidAmount: number) {
  const posCode = String(doc.place_of_supply_code || compStateCode || "37").padStart(2, "0");
  const supCode = String(compStateCode || "37").padStart(2, "0");
  const isIntraState = posCode === supCode;
  const rawItems = Array.isArray(doc.items) ? (doc.items as LineItem[]) : [];

  let subtotal = 0;
  let totalDiscount = 0;
  let taxableTotal = 0;
  let totalCgst = 0;
  let totalSgst = 0;
  let totalIgst = 0;

  const lines = rawItems.map((it) => {
    const qty = Math.max(0, Number(it.qty) || 0);
    const rate = Math.max(0, Number(it.rate) || 0);
    const baseAmount = round2(qty * rate);
    const dVal = Math.max(0, Number(it.discountValue) || 0);
    const discountAmount = it.discountType === "amount"
      ? round2(Math.min(baseAmount, dVal))
      : round2((baseAmount * Math.min(100, dVal)) / 100);
    const taxableValue = round2(Math.max(0, baseAmount - discountAmount));
    const gstRate = Math.max(0, Number(it.gstRate) || 0);
    let cgstAmount = 0;
    let sgstAmount = 0;
    let igstAmount = 0;
    if (isIntraState) {
      cgstAmount = round2((taxableValue * gstRate) / 200);
      sgstAmount = round2((taxableValue * gstRate) / 200);
    } else {
      igstAmount = round2((taxableValue * gstRate) / 100);
    }
    const lineTotal = round2(taxableValue + cgstAmount + sgstAmount + igstAmount);
    subtotal = round2(subtotal + baseAmount);
    totalDiscount = round2(totalDiscount + discountAmount);
    taxableTotal = round2(taxableTotal + taxableValue);
    totalCgst = round2(totalCgst + cgstAmount);
    totalSgst = round2(totalSgst + sgstAmount);
    totalIgst = round2(totalIgst + igstAmount);
    return {
      description: String(it.description || ""),
      hsnSac: String(it.hsnSac || ""),
      qty,
      unit: String(it.unit || "Nos"),
      rate,
      lineTotal,
    };
  });

  const totalTax = round2(totalCgst + totalSgst + totalIgst);
  const rawTotal = round2(taxableTotal + totalTax);
  const grandTotal = doc.round_off_enabled !== false ? Math.round(rawTotal) : rawTotal;
  const roundOff = round2(grandTotal - rawTotal);
  const balanceDue = round2(Math.max(0, grandTotal - paidAmount));

  return {
    lines,
    isIntraState,
    subtotal,
    totalDiscount,
    taxableTotal,
    totalCgst,
    totalSgst,
    totalIgst,
    totalTax,
    roundOff,
    grandTotal,
    paidAmount,
    balanceDue,
  };
}

function buildUpiPayLink(upiId: string, companyName: string, amount: number, docNumber: string): string {
  const pa = upiId.trim();
  if (!pa || !UPI_RE.test(pa) || !(amount > 0)) return "";
  const pn = encodeURIComponent((companyName.trim() || "IraSoft").slice(0, 40));
  const cleanNote = docNumber.trim().replace(/[^a-zA-Z0-9 ._-]+/g, "-").replace(/^-+|-+$/g, "").slice(0, 35);
  return `upi://pay?pa=${pa}&pn=${pn}&cu=INR&am=${amount.toFixed(2)}${cleanNote ? `&tn=${encodeURIComponent(cleanNote)}` : ""}`;
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: CORS_HEADERS });
  }
  if (req.method !== "POST") {
    return jsonResponse({ error: "Method not allowed" }, 405);
  }

  try {
    const supabaseUrl = Deno.env.get("SUPABASE_URL") ?? "";
    const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
    if (!supabaseUrl || !serviceRoleKey) {
      return jsonResponse({ error: "Server configuration missing" }, 500);
    }

    const authHeader = req.headers.get("Authorization") || "";
    const token = authHeader.replace(/^Bearer\s+/i, "").trim();
    if (!token) {
      return jsonResponse({ error: "Missing authorization token" }, 401);
    }

    const adminClient = createClient(supabaseUrl, serviceRoleKey, {
      auth: { autoRefreshToken: false, persistSession: false },
    });

    const { data: userData, error: authErr } = await adminClient.auth.getUser(token);
    const caller = userData?.user;
    if (authErr || !caller) {
      return jsonResponse({ error: "Invalid or expired session" }, 401);
    }

    const { data: callerProfile, error: profErr } = await adminClient
      .from("user_profiles")
      .select("id, role, is_active, full_name, email")
      .eq("id", caller.id)
      .maybeSingle();

    if (profErr || !callerProfile || !callerProfile.is_active || !["admin", "staff"].includes(callerProfile.role)) {
      return jsonResponse({ error: "Forbidden: Only active Admin or Staff users can email clients" }, 403);
    }

    const body = await req.json().catch(() => ({}));
    const docId = String(body?.doc_id || "").trim();
    const eventType = String(body?.event_type || "manual").trim().toLowerCase();
    const rawPdfBase64 = typeof body?.pdf_base64 === "string" ? body.pdf_base64.trim() : "";
    const rawPdfFilename = String(body?.pdf_filename || "").trim();
    if (!docId) {
      return jsonResponse({ error: "doc_id is required" }, 400);
    }

    const [docRes, setRes, payRes] = await Promise.all([
      adminClient.from("documents").select("*").eq("id", docId).maybeSingle(),
      adminClient.from("company_settings").select("*").eq("id", 1).maybeSingle(),
      adminClient.from("payments").select("amount").eq("invoice_id", docId),
    ]);

    if (docRes.error) return jsonResponse({ error: docRes.error.message }, 400);
    if (!docRes.data) return jsonResponse({ error: "Document not found" }, 404);
    if (setRes.error) return jsonResponse({ error: setRes.error.message }, 400);

    const doc = docRes.data as Record<string, unknown>;
    const settings = (setRes.data || {}) as Record<string, unknown>;
    const cl = (typeof doc.client_snapshot === "object" && doc.client_snapshot ? doc.client_snapshot : {}) as Record<string, unknown>;

    const recipientEmail = String(body?.custom_to || cl.email || "").trim();
    if (!EMAIL_RE.test(recipientEmail)) {
      return jsonResponse({
        code: "NO_CLIENT_EMAIL",
        error: "Client email address is missing or invalid on this document",
      }, 400);
    }

    const resendApiKey = (Deno.env.get("RESEND_API_KEY") || "").trim();
    if (!resendApiKey) {
      return jsonResponse({
        code: "EMAIL_NOT_CONFIGURED",
        error: "Automated email is not configured yet: add the RESEND_API_KEY secret in Supabase Edge Function Secrets.",
      }, 503);
    }

    const paidAmount = round2((payRes.data || []).reduce((sum, p) => sum + (Number(p.amount) || 0), 0));
    const m = computeTotals(doc, String(settings.state_code || "37"), paidAmount);

    const companyName = String(settings.company_name || "IraSoft Technologies").trim();
    const companyEmail = String(settings.email || "billing@irasofttech.in").trim();
    const companyPhone = String(settings.phone || "").trim();
    const companyWebsite = String(settings.website || "irasofttech.in").trim();
    const companyGstin = String(settings.gstin || "").trim();
    const primaryColor = HEX_RE.test(String(settings.primary_color || "")) ? String(settings.primary_color) : "#1E3A8A";
    const secondaryColor = HEX_RE.test(String(settings.secondary_color || "")) ? String(settings.secondary_color) : "#0D9488";

    const docType = String(doc.doc_type || "invoice");
    const docStatus = String(doc.status || "sent");
    const docNumber = String(doc.doc_number || "");
    const subtype = String(doc.subtype || (docType === "quotation" ? "Quotation" : docType === "credit_note" ? "Credit Note" : "Tax Invoice"));
    const dateIN = formatDateIN(doc.doc_date);
    const dueDateIN = formatDateIN(doc.due_date);

    const recipientName = String(cl.name || cl.company || "Valued Client").trim();
    const clientCompany = String(cl.company || cl.name || "").trim();
    const isPaidInvoice = docType === "invoice" && docStatus !== "draft" && m.balanceDue <= 0.01;
    const payableAmt = docType === "invoice" ? Math.max(0, m.balanceDue) : m.grandTotal;

    let subject = "";
    let headingTitle = "";
    let introCopy = "";
    let dateLabel = "Due Date";

    if (docType === "quotation") {
      dateLabel = "Valid Until";
      const isAccepted = docStatus === "accepted" || eventType === "accepted";
      if (isAccepted) {
        subject = `Confirmation: ${subtype} ${docNumber} — ${companyName} (${formatINR(m.grandTotal)})`;
        headingTitle = `${subtype} Confirmed`;
        introCopy = `We are delighted to confirm your approval of ${subtype} ${docNumber}. Our team has logged this confirmation and is preparing to initiate work in line with the commercial terms outlined below.`;
      } else {
        subject = `${subtype} ${docNumber} from ${companyName} — Valid Until ${dueDateIN} (${formatINR(m.grandTotal)})`;
        headingTitle = `Official ${subtype}`;
        introCopy = `Thank you for the opportunity to submit our commercial proposal. Please find the summary and PDF copy of ${subtype} ${docNumber} enclosed below for your review and confirmation.`;
      }
    } else if (docType === "credit_note") {
      dateLabel = "Issue Date";
      subject = `Credit Note ${docNumber} issued by ${companyName} (${formatINR(m.grandTotal)})`;
      headingTitle = "Credit Note Issued";
      introCopy = `Please find enclosed the official Credit Note ${docNumber} issued by ${companyName}${doc.linked_invoice_number ? ` against Invoice ${doc.linked_invoice_number}` : ""} for your accounting records.`;
    } else {
      dateLabel = "Due Date";
      if (isPaidInvoice) {
        subject = `Payment Receipt & Tax Invoice ${docNumber} — ${companyName} (${formatINR(m.grandTotal)})`;
        headingTitle = "Tax Invoice — Paid in Full";
        introCopy = `Thank you for your payment. Please find your settled Tax Invoice ${docNumber} and payment summary enclosed for your records.`;
      } else {
        subject = `${subtype} ${docNumber} from ${companyName} — Due ${dueDateIN} (${formatINR(m.balanceDue)})`;
        headingTitle = `${subtype} Issued`;
        introCopy = `Thank you for choosing ${companyName}. Please find your official ${subtype} (${docNumber}) dated ${dateIN} attached as a PDF, together with itemized pricing and remittance instructions below.`;
      }
    }

    const hasAttachment = rawPdfBase64.length > 0 && /^[A-Za-z0-9+/=\r\n]+$/.test(rawPdfBase64) && rawPdfBase64.length <= 5_500_000;
    const pdfFilename = (rawPdfFilename || `${docNumber.replace(/[^a-zA-Z0-9\-_]+/g, "-")}.pdf`).replace(/[^a-zA-Z0-9.\-_]/g, "-");

    const upiLink = (docType !== "credit_note" && !isPaidInvoice && payableAmt > 0)
      ? buildUpiPayLink(String(settings.upi_id || ""), companyName, payableAmt, docNumber)
      : "";

    const rowsHtml = m.lines.map((line, idx) => `
      <tr>
        <td style="padding:10px 8px;border-bottom:1px solid #E2E8F0;color:#475569;font-size:13px;text-align:center;">${idx + 1}</td>
        <td style="padding:10px 8px;border-bottom:1px solid #E2E8F0;color:#0F172A;font-size:13px;font-weight:600;line-height:1.45;">${escHtml(line.description)}</td>
        <td style="padding:10px 8px;border-bottom:1px solid #E2E8F0;color:#475569;font-size:12.5px;white-space:nowrap;">${escHtml(line.hsnSac || "—")}</td>
        <td style="padding:10px 8px;border-bottom:1px solid #E2E8F0;color:#0F172A;font-size:13px;text-align:right;white-space:nowrap;">${escHtml(line.qty)} ${escHtml(line.unit)}</td>
        <td style="padding:10px 8px;border-bottom:1px solid #E2E8F0;color:#0F172A;font-size:13px;text-align:right;white-space:nowrap;">${escHtml(formatIndianNumber(line.rate))}</td>
        <td style="padding:10px 8px;border-bottom:1px solid #E2E8F0;color:#0F172A;font-size:13px;font-weight:700;text-align:right;white-space:nowrap;">${escHtml(formatIndianNumber(line.lineTotal))}</td>
      </tr>
    `).join("");

    const taxSummaryRows = `
      <tr><td style="padding:5px 0;color:#475569;font-size:13px;">Subtotal</td><td style="padding:5px 0;text-align:right;color:#0F172A;font-size:13px;">${escHtml(formatINR(m.subtotal))}</td></tr>
      ${m.totalDiscount > 0 ? `<tr><td style="padding:5px 0;color:#475569;font-size:13px;">Discount</td><td style="padding:5px 0;text-align:right;color:#0F172A;font-size:13px;">- ${escHtml(formatINR(m.totalDiscount))}</td></tr>` : ""}
      <tr><td style="padding:5px 0;color:#475569;font-size:13px;">Taxable Amount</td><td style="padding:5px 0;text-align:right;color:#0F172A;font-size:13px;font-weight:600;">${escHtml(formatINR(m.taxableTotal))}</td></tr>
      ${m.isIntraState
        ? `<tr><td style="padding:5px 0;color:#475569;font-size:13px;">CGST</td><td style="padding:5px 0;text-align:right;color:#0F172A;font-size:13px;">${escHtml(formatINR(m.totalCgst))}</td></tr>
           <tr><td style="padding:5px 0;color:#475569;font-size:13px;">SGST</td><td style="padding:5px 0;text-align:right;color:#0F172A;font-size:13px;">${escHtml(formatINR(m.totalSgst))}</td></tr>`
        : `<tr><td style="padding:5px 0;color:#475569;font-size:13px;">IGST</td><td style="padding:5px 0;text-align:right;color:#0F172A;font-size:13px;">${escHtml(formatINR(m.totalIgst))}</td></tr>`}
      ${m.roundOff !== 0 ? `<tr><td style="padding:5px 0;color:#475569;font-size:13px;">Round Off</td><td style="padding:5px 0;text-align:right;color:#0F172A;font-size:13px;">${m.roundOff > 0 ? "+" : ""}${escHtml(formatINR(m.roundOff))}</td></tr>` : ""}
      <tr><td style="padding:10px 0 6px;border-top:2px solid ${primaryColor};color:${primaryColor};font-size:15px;font-weight:800;">Grand Total</td><td style="padding:10px 0 6px;border-top:2px solid ${primaryColor};text-align:right;color:${primaryColor};font-size:15px;font-weight:800;">${escHtml(formatINR(m.grandTotal))}</td></tr>
      ${docType === "invoice" && m.paidAmount > 0 ? `
        <tr><td style="padding:4px 0;color:#059669;font-size:13px;font-weight:600;">Amount Paid</td><td style="padding:4px 0;text-align:right;color:#059669;font-size:13px;font-weight:600;">- ${escHtml(formatINR(m.paidAmount))}</td></tr>
        <tr><td style="padding:4px 0;color:#0F172A;font-size:14px;font-weight:700;">Balance Due</td><td style="padding:4px 0;text-align:right;color:#DC2626;font-size:14px;font-weight:700;">${escHtml(formatINR(m.balanceDue))}</td></tr>
      ` : ""}
    `;

    const bankSectionHtml = (docType !== "credit_note" && !isPaidInvoice && (settings.bank_account_number || settings.upi_id))
      ? `
        <div style="margin-top:22px;background:#F8FAFC;border:1px solid #E2E8F0;border-radius:10px;padding:16px 18px;">
          <div style="font-size:11px;font-weight:700;text-transform:uppercase;letter-spacing:0.06em;color:${secondaryColor};margin-bottom:8px;">Payment &amp; Remittance Details</div>
          <table role="presentation" style="width:100%;border-collapse:collapse;font-size:13px;color:#334155;">
            ${settings.bank_account_name ? `<tr><td style="padding:2px 0;width:130px;color:#64748B;">Account Name:</td><td style="padding:2px 0;font-weight:600;color:#0F172A;">${escHtml(settings.bank_account_name)}</td></tr>` : ""}
            ${settings.bank_account_number ? `<tr><td style="padding:2px 0;color:#64748B;">Account Number:</td><td style="padding:2px 0;font-weight:700;color:#0F172A;">${escHtml(settings.bank_account_number)}</td></tr>` : ""}
            ${settings.bank_ifsc ? `<tr><td style="padding:2px 0;color:#64748B;">IFSC Code:</td><td style="padding:2px 0;font-weight:600;color:#0F172A;">${escHtml(settings.bank_ifsc)}</td></tr>` : ""}
            ${settings.bank_name ? `<tr><td style="padding:2px 0;color:#64748B;">Bank / Branch:</td><td style="padding:2px 0;">${escHtml(settings.bank_name)}${settings.bank_branch ? `, ${escHtml(settings.bank_branch)}` : ""}</td></tr>` : ""}
            ${settings.upi_id ? `<tr><td style="padding:2px 0;color:#64748B;">UPI ID:</td><td style="padding:2px 0;font-weight:700;color:${primaryColor};">${escHtml(settings.upi_id)}</td></tr>` : ""}
          </table>
          ${upiLink ? `<div style="margin-top:12px;"><a href="${escHtml(upiLink)}" style="display:inline-block;background:${primaryColor};color:#FFFFFF;text-decoration:none;font-size:13px;font-weight:700;padding:10px 18px;border-radius:8px;">Pay ${escHtml(formatINR(payableAmt))} via UPI</a></div>` : ""}
        </div>
      `
      : "";

    const htmlBody = `
      <!DOCTYPE html>
      <html>
      <body style="margin:0;padding:0;background:#F1F5F9;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,Helvetica,Arial,sans-serif;color:#0F172A;">
        <div style="max-width:680px;margin:24px auto;background:#FFFFFF;border:1px solid #E2E8F0;border-radius:12px;overflow:hidden;box-shadow:0 4px 16px rgba(15,23,42,0.06);">
          <div style="height:6px;background:linear-gradient(90deg, ${primaryColor}, ${secondaryColor});"></div>
          <div style="padding:26px 30px 20px;border-bottom:1px solid #E2E8F0;">
            <table role="presentation" style="width:100%;border-collapse:collapse;">
              <tr>
                <td style="vertical-align:middle;">
                  <div style="font-size:20px;font-weight:800;color:${primaryColor};">${escHtml(companyName)}</div>
                  <div style="font-size:12px;color:#64748B;margin-top:3px;">${companyWebsite ? escHtml(companyWebsite) : ""}${companyGstin && !/^not\s+registered$/i.test(companyGstin) ? ` · GSTIN: ${escHtml(companyGstin)}` : ""}</div>
                </td>
                <td style="vertical-align:middle;text-align:right;">
                  <span style="display:inline-block;background:#EFF6FF;color:${primaryColor};border:1px solid #BFDBFE;font-size:12px;font-weight:700;padding:5px 12px;border-radius:999px;">${escHtml(headingTitle)}</span>
                </td>
              </tr>
            </table>
          </div>

          <div style="padding:26px 30px;">
            <p style="margin:0 0 14px;font-size:14.5px;line-height:1.6;color:#0F172A;">Dear <strong>${escHtml(recipientName)}</strong>,</p>
            <p style="margin:0 0 20px;font-size:14px;line-height:1.65;color:#334155;">${escHtml(introCopy)}</p>

            <div style="background:#F8FAFC;border:1px solid #CBD5E1;border-radius:10px;padding:16px 18px;margin-bottom:22px;">
              <table role="presentation" style="width:100%;border-collapse:collapse;">
                <tr>
                  <td style="vertical-align:top;padding-right:12px;">
                    <div style="font-size:11px;font-weight:700;text-transform:uppercase;color:#64748B;">Document Details</div>
                    <div style="font-size:15px;font-weight:800;color:#0F172A;margin-top:4px;">${escHtml(docNumber)}</div>
                    <div style="font-size:12.5px;color:#475569;margin-top:4px;"><strong>Date:</strong> ${escHtml(dateIN)} &nbsp;|&nbsp; <strong>${escHtml(dateLabel)}:</strong> ${escHtml(dueDateIN)}</div>
                    ${clientCompany ? `<div style="font-size:12.5px;color:#475569;margin-top:2px;"><strong>Billed To:</strong> ${escHtml(clientCompany)}</div>` : ""}
                  </td>
                  <td style="vertical-align:top;text-align:right;">
                    <div style="font-size:11px;font-weight:700;text-transform:uppercase;color:#64748B;">${isPaidInvoice ? "Total Settled" : docType === "invoice" ? "Amount Due" : "Total Value"}</div>
                    <div style="font-size:22px;font-weight:800;color:${primaryColor};margin-top:4px;">${escHtml(formatINR(isPaidInvoice ? m.grandTotal : payableAmt))}</div>
                    <div style="font-size:11.5px;color:#64748B;margin-top:2px;">${escHtml(amountInWords(isPaidInvoice ? m.grandTotal : payableAmt))}</div>
                  </td>
                </tr>
              </table>
            </div>

            <table role="presentation" style="width:100%;border-collapse:collapse;margin-bottom:18px;">
              <thead>
                <tr style="background:${primaryColor};color:#FFFFFF;">
                  <th style="padding:8px;font-size:11px;text-transform:uppercase;text-align:center;width:30px;">#</th>
                  <th style="padding:8px;font-size:11px;text-transform:uppercase;text-align:left;">Description</th>
                  <th style="padding:8px;font-size:11px;text-transform:uppercase;text-align:left;">HSN/SAC</th>
                  <th style="padding:8px;font-size:11px;text-transform:uppercase;text-align:right;">Qty</th>
                  <th style="padding:8px;font-size:11px;text-transform:uppercase;text-align:right;">Rate</th>
                  <th style="padding:8px;font-size:11px;text-transform:uppercase;text-align:right;">Amount</th>
                </tr>
              </thead>
              <tbody>${rowsHtml}</tbody>
            </table>

            <table role="presentation" style="width:280px;margin-left:auto;border-collapse:collapse;">
              ${taxSummaryRows}
            </table>

            ${bankSectionHtml}

            ${(doc.notes || doc.terms) ? `
              <div style="margin-top:18px;padding-top:14px;border-top:1px dashed #CBD5E1;font-size:12.5px;line-height:1.55;color:#475569;">
                ${doc.notes ? `<div style="margin-bottom:6px;"><strong>Note:</strong> ${escHtml(doc.notes)}</div>` : ""}
                ${doc.terms ? `<div><strong>Terms &amp; Conditions:</strong><br/>${escHtml(doc.terms).replace(/\n/g, "<br/>")}</div>` : ""}
              </div>
            ` : ""}

            <p style="margin:24px 0 6px;font-size:13.5px;line-height:1.6;color:#334155;">
              ${hasAttachment ? `A printable A4 PDF copy (${escHtml(pdfFilename)}) is attached to this email for your records. ` : ""}If you have any questions or require further details, please feel free to reply directly to this email${companyPhone ? ` or call us on ${escHtml(companyPhone)}` : ""}.
            </p>
            <p style="margin:14px 0 0;font-size:13.5px;line-height:1.6;color:#0F172A;">
              Warm regards,<br/>
              <strong>Billing &amp; Accounts Team</strong><br/>
              <strong>${escHtml(companyName)}</strong><br/>
              <span style="font-size:12px;color:#64748B;">${[companyEmail, companyPhone, companyWebsite].filter(Boolean).map(escHtml).join(" · ")}</span>
            </p>
          </div>
        </div>
      </body>
      </html>
    `;

    const textLines = [
      `Dear ${recipientName},`,
      ``,
      introCopy,
      ``,
      `Document Number: ${docNumber}`,
      `Date: ${dateIN}`,
      `${dateLabel}: ${dueDateIN}`,
      `Grand Total: ${formatINR(m.grandTotal)} (${amountInWords(m.grandTotal)})`,
      docType === "invoice" ? `Balance Due: ${formatINR(m.balanceDue)}` : "",
      ``,
      `Items:`,
      ...m.lines.map((l, i) => `  ${i + 1}. ${l.description} (${l.qty} ${l.unit} x ${formatINR(l.rate)}) = ${formatINR(l.lineTotal)}`),
      ``,
      settings.bank_account_number ? `Bank Transfer: ${settings.bank_account_name} | A/C: ${settings.bank_account_number} | IFSC: ${settings.bank_ifsc} (${settings.bank_name})` : "",
      settings.upi_id ? `UPI ID: ${settings.upi_id}` : "",
      ``,
      `Warm regards,`,
      `Billing & Accounts Team`,
      `${companyName}`,
      [companyEmail, companyPhone, companyWebsite].filter(Boolean).join(" | "),
    ].filter(Boolean).join("\n");

    const envFrom = (Deno.env.get("EMAIL_FROM") || "").trim();
    const cleanCompanyLabel = companyName.replace(/[<>"]/g, "").trim() || "IraSoft Technologies";
    const fromHeader = envFrom || `${cleanCompanyLabel} <${EMAIL_RE.test(companyEmail) ? companyEmail : "billing@irasofttech.in"}>`;

    const resendPayload: Record<string, unknown> = {
      from: fromHeader,
      to: [recipientEmail],
      subject,
      html: htmlBody,
      text: textLines,
    };
    if (EMAIL_RE.test(companyEmail)) {
      resendPayload.reply_to = companyEmail;
    }
    if (hasAttachment) {
      resendPayload.attachments = [{
        filename: pdfFilename,
        content: rawPdfBase64.replace(/\s+/g, ""),
      }];
    }

    const resendRes = await fetch("https://api.resend.com/emails", {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Authorization: `Bearer ${resendApiKey}`,
      },
      body: JSON.stringify(resendPayload),
    });

    const resendData = await resendRes.json().catch(() => ({}));
    if (!resendRes.ok) {
      const msg = String(resendData?.message || resendData?.error || `Resend returned status ${resendRes.status}`);
      const domainError = /domain|verify|onboarding@resend\.dev/i.test(msg);
      return jsonResponse({
        code: domainError ? "RESEND_DOMAIN_ERROR" : "RESEND_API_ERROR",
        error: msg,
      }, 400);
    }

    return jsonResponse({
      ok: true,
      id: resendData?.id || "",
      to: recipientEmail,
      subject,
      attached_pdf: hasAttachment,
    });
  } catch (err) {
    return jsonResponse({ error: err instanceof Error ? err.message : "Unexpected email error" }, 500);
  }
});
