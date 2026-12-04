import type { Metadata } from "next";
import { notFound } from "next/navigation";
import { getTranslations } from "next-intl/server";
import { amountInWords, formatDateTime, formatINR } from "@pearl/shared";
import type { Receipt } from "@/components/bills/receipts-list";
import { getSupabaseServer } from "@/lib/supabase/server";
import { Letterhead, Watermark, type Clinic } from "../../../letterhead";
import { PrintToolbar } from "../../../print-toolbar";

export const metadata: Metadata = { title: "Print receipt" };
export const dynamic = "force-dynamic";

interface Money {
  billed_paise: number;
  paid_paise: number;
  due_paise: number;
  emi_pending_paise: number;
  emi: { provider: string; approved_paise: number; down_paise: number; finance_paise: number; remaining_paise: number; agreed_paise: number | null } | null;
}
export interface ReceiptPrint extends Receipt {
  header: Clinic & { terms?: string[] };
  patient_strip: { full_name: string; uhid: string; gender: string; age: number | null; phone: string | null; address: string; doctor: string | null };
  money: Money | null;
  plan: Receipt | null;
}

/**
 * One payment receipt on A4 (owner 04/12/2026): number, day, patient, what it was for, each mode with
 * its reference, the amount in words; for EMI the plan (approved, down payment, finance pays,
 * remaining), and the treatment's money after it. White paper like every print page.
 */
export default async function PrintReceiptPage({ params }: { params: Promise<{ id: string }> }) {
  const { id } = await params;
  if (!/^[0-9a-f-]{36}$/.test(id)) notFound();
  const t = await getTranslations("printReceipt");
  const g = await getTranslations("patientForm.genders");
  const supabase = await getSupabaseServer();
  const { data, error } = await supabase.rpc("receipt_print_data", { p_id: id });
  if (error || !data) notFound();
  const r = data as ReceiptPrint;
  const p = r.patient_strip;
  const age = [p.age !== null ? `${p.age} ${t("years")}` : null, g(p.gender || "unknown")].filter(Boolean).join(" / ");
  const plan = r.kind === "emi" ? r : r.plan;
  return (
    <>
      <PrintToolbar />
      <div className="sheet bill">
        {r.cancelled_at && <div className="stamp">{t("cancelled")}</div>}
        <Watermark clinic={r.header} />
        <Letterhead clinic={r.header} ids />

        <div className="bill-head">
          <div className="doc-title">{t(`title.${r.kind}`)}</div>
          <dl className="bill-ref">
            <div>
              <dt>{t("no")}</dt>
              <dd>{r.receipt_no}</dd>
            </div>
            <div>
              <dt>{t("date")}</dt>
              <dd>{formatDateTime(new Date(r.received_at))}</dd>
            </div>
          </dl>
        </div>

        <div className="parties">
          <section>
            <div className="label">{t("receivedFrom")}</div>
            <div className="patient-name">{p.full_name}</div>
            <div>{[`${t("uhid")} ${p.uhid}`, age, p.phone].filter(Boolean).join("  ·  ")}</div>
            {p.address && <div className="soft">{p.address}</div>}
          </section>
          <dl className="facts">
            <div>
              <dt>{t("for")}</dt>
              <dd>{r.treatment ?? (r.bill_no ? t("billNo", { no: r.bill_no }) : t("general"))}</dd>
            </div>
            {r.bill_no && r.treatment && (
              <div>
                <dt>{t("bill")}</dt>
                <dd>{r.bill_no}</dd>
              </div>
            )}
            {r.ip_number && (
              <div>
                <dt>{t("ip")}</dt>
                <dd>{r.ip_number}</dd>
              </div>
            )}
            {p.doctor && (
              <div>
                <dt>{t("doctor")}</dt>
                <dd>{p.doctor}</dd>
              </div>
            )}
          </dl>
        </div>

        <table className="items">
          <thead>
            <tr>
              <th className="num idx">#</th>
              <th>{t("mode")}</th>
              <th>{t("reference")}</th>
              <th className="num">{t("amount")}</th>
            </tr>
          </thead>
          <tbody>
            {r.lines.map((l, i) => (
              <tr key={i}>
                <td className="num idx">{i + 1}</td>
                <td>{l.mode}</td>
                <td>{l.reference ?? "—"}</td>
                <td className="num">{formatINR(l.amount_paise, { symbol: false })}</td>
              </tr>
            ))}
          </tbody>
        </table>

        <div className="summary">
          <div className="summary-left">
            {plan && (
              <table className="mini" data-testid="print-emi">
                <caption>{t("emiTitle", { provider: plan.emi_provider ?? "" })}</caption>
                <tbody>
                  {plan.agreed_paise !== null && (
                    <tr>
                      <td>{t("agreed")}</td>
                      <td className="num">{formatINR(plan.agreed_paise)}</td>
                    </tr>
                  )}
                  <tr>
                    <td>{t("approved")}</td>
                    <td className="num">{formatINR(plan.emi_approved_paise ?? 0)}</td>
                  </tr>
                  <tr>
                    <td>{t("down")}</td>
                    <td className="num">{formatINR(plan.emi_down_paise ?? 0)}</td>
                  </tr>
                  <tr>
                    <td>{t("financePays")}</td>
                    <td className="num">{formatINR((plan.emi_approved_paise ?? 0) - (plan.emi_down_paise ?? 0))}</td>
                  </tr>
                  {plan.agreed_paise !== null && (
                    <tr>
                      <td>{t("remaining")}</td>
                      <td className="num">{formatINR(Math.max(plan.agreed_paise - (plan.emi_approved_paise ?? 0), 0))}</td>
                    </tr>
                  )}
                </tbody>
              </table>
            )}
            {r.note && <p className="soft">{r.note}</p>}
          </div>
          <div className="summary-right">
            <table className="totals">
              <tbody>
                <tr className="grand">
                  <td>{t("received")}</td>
                  <td>{formatINR(r.total_paise)}</td>
                </tr>
                {r.money && (
                  <>
                    <tr>
                      <td>{t("paidSoFar")}</td>
                      <td>{formatINR(r.money.paid_paise)}</td>
                    </tr>
                    {r.money.emi_pending_paise > 0 && (
                      <tr>
                        <td>{t("financePending")}</td>
                        <td>{formatINR(r.money.emi_pending_paise)}</td>
                      </tr>
                    )}
                    <tr className="due">
                      <td>{t("balanceDue")}</td>
                      <td>{formatINR(r.money.due_paise)}</td>
                    </tr>
                  </>
                )}
              </tbody>
            </table>
            <p className="words">{amountInWords(r.total_paise)}</p>
          </div>
        </div>

        <div className="bill-foot">
          {(r.header?.terms?.length ?? 0) > 0 && (
            <section className="terms-box">
              <h2 className="terms-title">{t("terms")}</h2>
              <ol className="terms">
                {r.header.terms!.map((term, i) => (
                  <li key={i}>{term}</li>
                ))}
              </ol>
            </section>
          )}
          <div className="signatory">
            <div>
              {t("forClinic")} {r.header?.name}
            </div>
            <div className="sign-line" />
            <strong>{r.header?.signatory_label}</strong>
            {r.received_by_name && <div className="soft">{t("receivedBy", { name: r.received_by_name })}</div>}
          </div>
        </div>
      </div>
    </>
  );
}
