import type { Metadata } from "next";
import { notFound } from "next/navigation";
import { getTranslations } from "next-intl/server";
import { amountInWords, formatDate, formatDateTime, formatINR } from "@pearl/shared";
import type { Receipt } from "@/components/bills/receipts-list";
import { getSupabaseServer } from "@/lib/supabase/server";
import { Letterhead, Watermark, type Clinic } from "../../../letterhead";
import { PrintToolbar } from "../../../print-toolbar";
import type { ReceiptPrint } from "../../receipt/[id]/page";

export const metadata: Metadata = { title: "Print treatment receipts" };
export const dynamic = "force-dynamic";

interface TreatmentReceipts {
  treatment: { id: string; name: string; start_date: string; agreed_price_paise: number | null; package_price_paise: number; pricing: string };
  money: NonNullable<ReceiptPrint["money"]>;
  header: Clinic & { terms?: string[] };
  patient_strip: ReceiptPrint["patient_strip"];
  receipts: Receipt[];
  other_payments: { received_at: string; mode: string; amount_paise: number; reference: string | null }[];
}

/**
 * Every receipt of one treatment on one page (owner 04/12/2026: "print individual or for that
 * treatment all"): each receipt with its modes, payments made at a bill's Finalize, the EMI plan,
 * and agreed / paid / finance still to come / balance.
 */
export default async function PrintTreatmentReceiptsPage({ params }: { params: Promise<{ id: string }> }) {
  const { id } = await params;
  if (!/^[0-9a-f-]{36}$/.test(id)) notFound();
  const t = await getTranslations("printReceipt");
  const g = await getTranslations("patientForm.genders");
  const supabase = await getSupabaseServer();
  const { data, error } = await supabase.rpc("treatment_receipts_print", { p_treatment_id: id });
  if (error || !data) notFound();
  const d = data as TreatmentReceipts;
  const p = d.patient_strip;
  const age = [p.age !== null ? `${p.age} ${t("years")}` : null, g(p.gender || "unknown")].filter(Boolean).join(" / ");
  const live = d.receipts.filter((r) => !r.cancelled_at);
  const total = live.reduce((s, r) => s + r.total_paise, 0) + d.other_payments.reduce((s, x) => s + x.amount_paise, 0);
  const agreed = d.treatment.agreed_price_paise ?? (d.treatment.pricing === "package" ? d.treatment.package_price_paise : null);
  const emi = d.money.emi;
  let n = 0;
  return (
    <>
      <PrintToolbar />
      <div className="sheet bill">
        <Watermark clinic={d.header} />
        <Letterhead clinic={d.header} ids />
        <div className="bill-head">
          <div className="doc-title">
            {t("allTitle")}
            <div className="soft">{d.treatment.name}</div>
          </div>
          <dl className="bill-ref">
            <div>
              <dt>{t("started")}</dt>
              <dd>{formatDate(new Date(d.treatment.start_date))}</dd>
            </div>
            <div>
              <dt>{t("printedOn")}</dt>
              <dd>{formatDate(new Date())}</dd>
            </div>
          </dl>
        </div>
        <div className="parties">
          <section>
            <div className="label">{t("receivedFrom")}</div>
            <div className="patient-name">{p.full_name}</div>
            <div>{[`${t("uhid")} ${p.uhid}`, age, p.phone].filter(Boolean).join("  ·  ")}</div>
          </section>
          <dl className="facts">
            <div>
              <dt>{t("for")}</dt>
              <dd>{d.treatment.name}</dd>
            </div>
            {p.doctor && (
              <div>
                <dt>{t("doctor")}</dt>
                <dd>{p.doctor}</dd>
              </div>
            )}
          </dl>
        </div>

        <table className="items" data-testid="all-receipts">
          <thead>
            <tr>
              <th className="num idx">#</th>
              <th>{t("no")}</th>
              <th>{t("date")}</th>
              <th>{t("paidBy")}</th>
              <th className="num">{t("amount")}</th>
            </tr>
          </thead>
          <tbody>
            {d.receipts.map((r) => (
              <tr key={r.id} className={r.cancelled_at ? "soft" : undefined}>
                <td className="num idx">{++n}</td>
                <td>
                  {r.receipt_no}
                  {r.cancelled_at && ` (${t("cancelled")})`}
                  {r.kind !== "normal" && <div className="soft">{t(`title.${r.kind}`)}</div>}
                </td>
                <td>{formatDateTime(new Date(r.received_at))}</td>
                <td>{r.lines.map((l) => [l.mode, formatINR(l.amount_paise), l.reference].filter(Boolean).join(" · ")).join("; ")}</td>
                <td className="num">{r.cancelled_at ? "—" : formatINR(r.total_paise, { symbol: false })}</td>
              </tr>
            ))}
            {d.other_payments.map((x, i) => (
              <tr key={`o${i}`}>
                <td className="num idx">{++n}</td>
                <td className="soft">{t("atBill")}</td>
                <td>{formatDateTime(new Date(x.received_at))}</td>
                <td>{[x.mode, x.reference].filter(Boolean).join(" · ")}</td>
                <td className="num">{formatINR(x.amount_paise, { symbol: false })}</td>
              </tr>
            ))}
          </tbody>
        </table>

        <div className="summary">
          <div className="summary-left">
            {emi && (
              <table className="mini" data-testid="print-emi">
                <caption>{t("emiTitle", { provider: emi.provider })}</caption>
                <tbody>
                  <tr>
                    <td>{t("approved")}</td>
                    <td className="num">{formatINR(emi.approved_paise)}</td>
                  </tr>
                  <tr>
                    <td>{t("down")}</td>
                    <td className="num">{formatINR(emi.down_paise)}</td>
                  </tr>
                  <tr>
                    <td>{t("financePays")}</td>
                    <td className="num">{formatINR(emi.finance_paise)}</td>
                  </tr>
                  <tr>
                    <td>{t("remaining")}</td>
                    <td className="num">{formatINR(emi.remaining_paise)}</td>
                  </tr>
                </tbody>
              </table>
            )}
          </div>
          <div className="summary-right">
            <table className="totals">
              <tbody>
                {agreed !== null && (
                  <tr>
                    <td>{t("agreed")}</td>
                    <td>{formatINR(agreed)}</td>
                  </tr>
                )}
                <tr className="grand">
                  <td>{t("totalReceived")}</td>
                  <td>{formatINR(total)}</td>
                </tr>
                {d.money.emi_pending_paise > 0 && (
                  <tr>
                    <td>{t("financePending")}</td>
                    <td>{formatINR(d.money.emi_pending_paise)}</td>
                  </tr>
                )}
                <tr className="due">
                  <td>{t("balanceDue")}</td>
                  <td>{formatINR(d.money.due_paise)}</td>
                </tr>
              </tbody>
            </table>
            <p className="words">{amountInWords(total)}</p>
          </div>
        </div>

        <div className="bill-foot">
          <div className="signatory">
            <div>
              {t("forClinic")} {d.header?.name}
            </div>
            <div className="sign-line" />
            <strong>{d.header?.signatory_label}</strong>
          </div>
        </div>
      </div>
    </>
  );
}
