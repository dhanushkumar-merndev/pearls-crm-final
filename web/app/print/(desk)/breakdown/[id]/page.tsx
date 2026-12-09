import type { Metadata } from "next";
import { notFound } from "next/navigation";
import { getTranslations } from "next-intl/server";
import { formatDate } from "@pearl/shared";
import type { BreakdownBill } from "@/components/breakdown/types";
import { getSupabaseServer } from "@/lib/supabase/server";
import { IpBill, type IpPayment, type IpStay } from "../../../ip-bill";
import type { Clinic } from "../../../letterhead";
import { CopyLabel } from "../../../copy-choice";
import { PrintToolbar } from "../../../print-toolbar";

export const metadata: Metadata = { title: "Print breakdown bill" };
export const dynamic = "force-dynamic";

interface PrintBreakdown extends BreakdownBill {
  copy: "original" | "duplicate" | "draft" | "cancelled";
  header: Clinic & { terms?: string[] };
  patient_strip: {
    full_name: string;
    uhid: string;
    gender: string;
    age: number | null;
    phone: string | null;
    address: string;
    doctor: string | null;
    treatment?: string;
    ip_number?: string;
    admitted_at?: string;
    discharged_at?: string | null;
    diagnosis?: string | null;
    procedures?: string[] | null;
    surgeon?: string | null;
    session_dates?: string[] | null;
  };
}


/**
 * A4 breakdown bill for the insurance company, in the clinic's IP bill layout (owner 04/12/2026):
 * facts grid, charges by group with the total in words, billing details with SAC / HSN, CGST, SGST and
 * discount, bed details and what was paid on its bills. Header frozen at finalize; white paper.
 */
export default async function PrintBreakdownPage({
  params,
  searchParams,
}: {
  params: Promise<{ id: string }>;
  searchParams: Promise<{ preview?: string }>;
}) {
  const { id } = await params;
  // ?preview=1: shown inside the app's Preview pop-up. Not a printed copy, so it isn't counted
  // (the next real print stays the Original) and there is no Close / Print bar.
  const preview = (await searchParams).preview === "1";
  if (!/^[0-9a-f-]{36}$/.test(id)) notFound();
  const t = await getTranslations("printBreakdown");
  const g = await getTranslations("patientForm.genders");
  const supabase = await getSupabaseServer();
  const { data, error } = await supabase.rpc("breakdown_print_data", { p_id: id, p_count: !preview });
  if (error || !data) notFound();
  const b = data as PrintBreakdown;
  const p = b.patient_strip;
  const age = [p.age !== null ? `${p.age} ${t("years")}` : null, g(p.gender || "unknown")].filter(Boolean).join(" / ");
  // The clinic's IP bill layout (owner 04/12/2026): facts, summary, billing details, bed, payments.
  const { data: ex } = await supabase.rpc("ip_bill_extras", { p_breakdown_id: id });
  const extras = (ex ?? { stay: null, payments: [], referred_by: null }) as { stay: IpStay | null; payments: IpPayment[]; referred_by: string | null };

  // Original / Duplicate: chosen on the toolbar (owner 09/12/2026).
  const copyKind = b.copy === "original" || b.copy === "duplicate" ? b.copy : null;
  return (
    <>
      {!preview && <PrintToolbar copy={copyKind} />}
      <IpBill
        testId="breakdown-ip-bill"
        header={b.header}
        title={t("title")}
        subtitle={t("subtitle")}
        copy={copyKind && <CopyLabel initial={copyKind} labels={{ original: t("copy.original"), duplicate: t("copy.duplicate") }} />}
        stamp={b.copy === "cancelled" || b.copy === "draft" ? t(`stamp.${b.copy}`) : null}
        billNo={b.bb_no}
        billDate={b.bill_date}
        patient={{ full_name: p.full_name, uhid: p.uhid, phone: p.phone, ageSex: age, consultant: b.doctor ?? p.doctor ?? p.surgeon ?? null }}
        stay={extras.stay}
        referredBy={extras.referred_by}
        extra={[
          [t("treatment"), b.treatment ?? p.treatment],
          [t("sessions"), b.sessions.length ? b.sessions.map((x) => formatDate(new Date(x.date))).join(", ") : null],
          [t("diagnosis"), p.diagnosis],
          [t("insurer"), b.insurer],
          [t("tpa"), b.tpa],
          [t("policyNo"), b.policy_no],
          [t("claimNo"), b.claim_no],
        ]}
        lines={b.lines.map((l) => ({
          category: l.category,
          pharmacy: l.category_code === "pharmacy",
          date: l.service_date,
          description: l.description,
          code: l.hsn_sac ?? null,
          charges_paise: l.unit_paise,
          qty: Number(l.qty),
          gst_rate_bp: l.gst_rate_bp,
          discount_paise: l.discount_paise ?? 0,
          amount_paise: l.amount_paise,
        }))}
        payments={extras.payments}
        otherLabel={t("other")}
      />
    </>
  );
}
