import type { ReactNode } from "react";
import { getTranslations } from "next-intl/server";
import { amountInWords, formatDate, formatDateTime, formatINR } from "@pearl/shared";
import { Letterhead, Watermark, type Clinic } from "./letterhead";

/** One charge line in the IP-bill layout (from a final bill's items or a breakdown's lines). */
export interface IpLine {
  category: string | null;
  /** "pharmacy" groups print an HSN column; others a SAC column. */
  pharmacy: boolean;
  date: string | null;
  description: string;
  sub?: string | null;
  code: string | null;
  charges_paise: number;
  qty: number;
  gst_rate_bp: number;
  discount_paise: number;
  amount_paise: number;
}

export interface IpPayment {
  receipt_no: string | null;
  received_at: string;
  mode: string;
  reference: string | null;
  amount_paise: number;
}

export interface IpStay {
  ip_number: string;
  admitted_at: string;
  discharged_at: string | null;
  room_type: string | null;
  room_label: string | null;
  attender: string | null;
  procedures: string[] | null;
  surgeons: string | null;
}

export interface IpBillProps {
  header: Clinic & { terms?: string[] };
  title: string;
  subtitle?: string | null;
  copy?: ReactNode;
  stamp?: string | null;
  billNo: string | null;
  billDate: string;
  patient: { full_name: string; uhid: string; phone: string | null; ageSex: string; consultant: string | null };
  stay: IpStay | null;
  referredBy: string | null;
  /** More facts for the grid (insurer, TPA, policy no. …), shown only when filled. */
  extra?: [string, string | null | undefined][];
  lines: IpLine[];
  payments: IpPayment[];
  otherLabel: string;
  testId?: string;
}

const money = (p: number) => formatINR(p, { symbol: false });
const pct = (bp: number) => `${bp / 200}%`;

/** "9 hrs 50 min" between two instants. */
function duration(fromIso: string, toIso: string | null): string {
  const mins = Math.max(Math.round((Date.parse(toIso ?? new Date().toISOString()) - Date.parse(fromIso)) / 60_000), 0);
  return `${Math.floor(mins / 60)} hrs ${mins % 60} min`;
}

/**
 * The clinic's IP bill layout (owner 04/12/2026, from their "FORMAT OF IP BILL" sample): facts grid,
 * summary of charges with bill amount / received / balance and the amount in words, then "Billing
 * details" by group (date, SAC or HSN, charges, qty, CGST, SGST, discount, amount, group total), bed
 * details, payment receipts with the total collected, terms and signatory. White A4 like every print.
 */
export async function IpBill(p: IpBillProps) {
  const t = await getTranslations("printIpBill");
  const groups: { name: string; pharmacy: boolean; lines: IpLine[]; total: number }[] = [];
  for (const l of p.lines) {
    const name = l.category ?? p.otherLabel;
    const g = groups.find((x) => x.name === name) ?? groups[groups.push({ name, pharmacy: l.pharmacy, lines: [], total: 0 }) - 1]!;
    g.pharmacy = g.pharmacy && l.pharmacy;
    g.lines.push(l);
    g.total += l.amount_paise;
  }
  const total = groups.reduce((s, g) => s + g.total, 0);
  const received = p.payments.reduce((s, x) => s + x.amount_paise, 0);
  const balance = Math.max(total - received, 0);
  const s = p.stay;
  const facts: [string, string | null | undefined, boolean?][] = [
    [t("name"), p.patient.full_name],
    [t("contact"), p.patient.phone],
    [t("ageSex"), p.patient.ageSex],
    [t("uhid"), p.patient.uhid],
    [t("consultant"), s?.surgeons ?? p.patient.consultant],
    [t("admissionDate"), s ? formatDateTime(new Date(s.admitted_at)) : null],
    [t("billNoIp"), [p.billNo, s?.ip_number].filter(Boolean).join(" / ") || "—"],
    [t("roomType"), s ? [s.room_type, s.room_label].filter(Boolean).join(" / ") : null],
    [t("dischargedDate"), s?.discharged_at ? formatDateTime(new Date(s.discharged_at)) : null],
    [t("referredBy"), p.referredBy],
    [t("attender"), s?.attender],
    ...(p.extra ?? []).map(([k, v]) => [k, v] as [string, string | null | undefined]),
    [t("procedure"), s?.procedures?.length ? s.procedures.join(", ") : null, true],
  ];

  return (
    <div className="sheet bill ipb" data-testid={p.testId}>
      {p.stamp && <div className="stamp">{p.stamp}</div>}
      <Watermark clinic={p.header} />
      <Letterhead clinic={p.header} ids />
      <div className="ipb-title">
        {p.title}
        {p.copy && <span className="copy">{p.copy}</span>}
        {p.subtitle && <div className="ipb-subtitle">{p.subtitle}</div>}
      </div>

      <dl className="ipb-facts" data-testid="ipb-facts">
        {facts
          .filter(([, v]) => v)
          .map(([k, v, wide]) => (
            <div key={k} className={wide ? "wide" : undefined}>
              <dt>{k}</dt>
              <dd>{v}</dd>
            </div>
          ))}
        <div>
          <dt>{t("billDate")}</dt>
          <dd>{formatDate(new Date(p.billDate))}</dd>
        </div>
      </dl>

      <table className="ipb-table ipb-summary" data-testid="ipb-summary">
        <thead>
          <tr>
            <th className="num idx">{t("si")}</th>
            <th>{t("particulars")}</th>
            <th className="num">{t("amt")}</th>
          </tr>
        </thead>
        <tbody>
          {groups.map((g, i) => (
            <tr key={g.name}>
              <td className="num idx">{i + 1}</td>
              <td>{g.name}</td>
              <td className="num">{t("rs", { amount: money(g.total) })}</td>
            </tr>
          ))}
        </tbody>
        <tfoot>
          <tr>
            <td />
            <td>{t("billAmount")}</td>
            <td className="num">{t("rs", { amount: money(total) })}</td>
          </tr>
          <tr>
            <td />
            <td>{t("netAmount")}</td>
            <td className="num">{t("rs", { amount: money(total) })}</td>
          </tr>
          <tr>
            <td />
            <td>{t("received")}</td>
            <td className="num">{t("rs", { amount: money(received) })}</td>
          </tr>
          <tr className="strong">
            <td />
            <td>{t("balance")}</td>
            <td className="num">{t("rs", { amount: money(balance) })}</td>
          </tr>
        </tfoot>
      </table>
      <p className="ipb-words">
        {t("amountInWords")}: {amountInWords(total)}
      </p>

      <h2 className="ipb-h">{t("billingDetails")}</h2>
      {groups.map((g) => (
        <table key={g.name} className="ipb-table ipb-lines" data-testid="ipb-group">
          <caption>{g.name}</caption>
          <thead>
            <tr>
              <th className="num idx">{t("si")}</th>
              <th>{t("date")}</th>
              <th>{t("particulars")}</th>
              <th>{g.pharmacy ? t("hsn") : t("sac")}</th>
              <th className="num">{t("charges")}</th>
              <th className="num">{t("qty")}</th>
              <th className="num">{t("cgst")}</th>
              <th className="num">{t("sgst")}</th>
              <th className="num">{t("discount")}</th>
              <th className="num">{t("amt")}</th>
            </tr>
          </thead>
          <tbody>
            {g.lines.map((l, i) => (
              <tr key={i}>
                <td className="num idx">{i + 1}</td>
                <td className="nowrap">{l.date ? formatDate(new Date(l.date)) : ""}</td>
                <td>
                  {l.description}
                  {l.sub && <div className="item-sub">{l.sub}</div>}
                </td>
                <td className="nowrap">{l.code ?? ""}</td>
                <td className="num">{money(l.charges_paise)}</td>
                <td className="num">{l.qty}</td>
                <td className="num">{l.gst_rate_bp > 0 ? pct(l.gst_rate_bp) : "0%"}</td>
                <td className="num">{l.gst_rate_bp > 0 ? pct(l.gst_rate_bp) : "0%"}</td>
                <td className="num">{l.discount_paise > 0 ? money(l.discount_paise) : ""}</td>
                <td className="num">{money(l.amount_paise)}</td>
              </tr>
            ))}
          </tbody>
          <tfoot>
            <tr>
              <td colSpan={9}>{t("total")}</td>
              <td className="num">{t("rs", { amount: money(g.total) })}</td>
            </tr>
          </tfoot>
        </table>
      ))}

      {s && (
        <>
          <h2 className="ipb-h">{t("bedDetails")}</h2>
          <table className="ipb-table" data-testid="ipb-bed">
            <thead>
              <tr>
                <th className="num idx">{t("si")}</th>
                <th>{t("fromDate")}</th>
                <th>{t("toDate")}</th>
                <th>{t("duration")}</th>
                <th>{t("bedNo")}</th>
                <th>{t("bedCategory")}</th>
              </tr>
            </thead>
            <tbody>
              <tr>
                <td className="num idx">1</td>
                <td>{formatDateTime(new Date(s.admitted_at))}</td>
                <td>{s.discharged_at ? formatDateTime(new Date(s.discharged_at)) : "—"}</td>
                <td>{duration(s.admitted_at, s.discharged_at)}</td>
                <td>{s.room_label ?? "—"}</td>
                <td>{s.room_type ?? "—"}</td>
              </tr>
            </tbody>
          </table>
        </>
      )}

      <h2 className="ipb-h">{t("payments")}</h2>
      {p.payments.length === 0 ? (
        <p className="soft">{t("noPayments")}</p>
      ) : (
        <ul className="ipb-payments" data-testid="ipb-payments">
          {p.payments.map((x, i) => (
            <li key={i}>
              {t(x.receipt_no ? "receiptLine" : "paymentLine", {
                no: x.receipt_no ?? "",
                when: formatDateTime(new Date(x.received_at)),
                amount: money(x.amount_paise),
                mode: [x.mode, x.reference].filter(Boolean).join(" "),
              })}
            </li>
          ))}
        </ul>
      )}
      <p className="ipb-words">
        {t("collected", { words: amountInWords(received), amount: money(received) })}
      </p>

      <div className="bill-foot">
        {(p.header?.terms?.length ?? 0) > 0 && (
          <section className="terms-box">
            <h2 className="terms-title">{t("terms")}</h2>
            <ol className="terms">
              {p.header.terms!.map((term, i) => (
                <li key={i}>{term}</li>
              ))}
            </ol>
          </section>
        )}
        <div className="signatory">
          <div>
            {t("for")} {p.header?.name}
          </div>
          <div className="sign-line" />
          <strong>{p.header?.signatory_label ?? t("authorised")}</strong>
        </div>
      </div>
    </div>
  );
}
