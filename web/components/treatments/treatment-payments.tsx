"use client";

import { useQuery } from "@tanstack/react-query";
import { Printer } from "lucide-react";
import { useTranslations } from "next-intl";
import { formatDateTime, formatINR } from "@pearl/shared";
import { PaidBills, type PaymentRef } from "@/components/patients/timeline-event";
import { RowSkeletons } from "@/components/ui/skeletons";
import { StatusBadge } from "@/components/ui/status-badge";
import { Table, TD, TH, THead, TR } from "@/components/ui/table";
import { rpc } from "@/lib/rpc";
import { cn } from "@/lib/utils";

export interface TreatmentPayment extends PaymentRef {
  received_at: string;
  receipt_id: string | null;
  receipt_no: string | null;
  emi_part: "down" | "remaining" | null;
}

/**
 * A treatment's money on its Care card (owner 05/12/2026): every payment, advance (EMI down payment,
 * remaining, finance company) and refund for it, newest first, with the receipt to print.
 */
export function TreatmentPayments({ treatmentId }: { treatmentId: string }) {
  const t = useTranslations("treatments.payments");
  const k = useTranslations("patientFile.payments");
  const list = useQuery({
    queryKey: ["treatment_payments", treatmentId],
    queryFn: () => rpc<TreatmentPayment[]>("treatment_payments", { p_treatment_id: treatmentId }),
    staleTime: 0,
  });
  if (list.isPending) return <RowSkeletons rows={1} />;
  const rows = list.data ?? [];
  if (rows.length === 0) return null;
  return (
    <section className="flex flex-col gap-2" data-testid="treatment-payments" aria-label={t("title")}>
      <h3 className="text-[0.95rem] font-medium">{t("title")}</h3>
      <Table>
        <THead>
          <tr>
            <TH>{t("date")}</TH>
            <TH>{t("what")}</TH>
            <TH>{t("mode")}</TH>
            <TH>{t("receipt")}</TH>
            <TH className="text-right">{t("amount")}</TH>
          </tr>
        </THead>
        <tbody>
          {rows.map((p) => (
            <TR key={p.payment_id} className={cn(p.cancelled && "text-text-secondary")}>
              <TD className="whitespace-nowrap">{formatDateTime(new Date(p.received_at))}</TD>
              <TD>
                <span className={cn(p.cancelled && "line-through")}>
                  {p.emi_part ? t(`part.${p.emi_part}`) : k(`kind.${p.kind}`)}
                </span>
                {p.cancelled && <StatusBadge kind="critical" label={t("cancelled")} className="ml-2" />}
                {p.bills.length > 0 && (
                  <span className="block text-[0.9rem] text-text-secondary">
                    <PaidBills bills={p.bills} />
                  </span>
                )}
              </TD>
              <TD>
                {p.mode ?? "—"}
                {p.reference && <span className="block text-[0.9rem] text-text-secondary">{t("ref", { ref: p.reference })}</span>}
              </TD>
              <TD>
                {p.receipt_id ? (
                  <a
                    className="inline-flex items-center gap-1 text-link underline-offset-4 hover:underline"
                    href={`/print/receipt/${p.receipt_id}`}
                    target="_blank"
                    rel="noopener"
                    title={t("printReceipt")}
                  >
                    <Printer aria-hidden className="size-4" />
                    {p.receipt_no}
                  </a>
                ) : (
                  "—"
                )}
              </TD>
              <TD className={cn("text-right tabular-nums", p.cancelled && "line-through")}>
                {p.kind === "refund" ? `−${formatINR(p.amount_paise)}` : formatINR(p.amount_paise)}
              </TD>
            </TR>
          ))}
        </tbody>
      </Table>
    </section>
  );
}
