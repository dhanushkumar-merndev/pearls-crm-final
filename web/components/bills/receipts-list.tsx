"use client";

import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { BadgeIndianRupee, CircleX, Printer } from "lucide-react";
import { useTranslations } from "next-intl";
import { useState } from "react";
import { formatDateTime, formatINR, istDateString } from "@pearl/shared";
import { MoneyInput } from "@/components/forms/money-input";
import { Button } from "@/components/ui/button";
import { Card, CardTitle } from "@/components/ui/card";
import { DatePicker } from "@/components/ui/date-picker";
import { Dialog, DialogContent } from "@/components/ui/dialog";
import { Field, Textarea } from "@/components/ui/form";
import { Input } from "@/components/ui/input";
import { RowSkeletons } from "@/components/ui/skeletons";
import { StatusBadge } from "@/components/ui/status-badge";
import { EmptyRow, Table, TD, TH, THead, TR } from "@/components/ui/table";
import { asAppError, newId, rpc } from "@/lib/rpc";
import { cancelReceiptSchema, financeReceivedSchema } from "@/lib/schemas/billing";
import { useFeedback } from "@/lib/use-feedback";
import { useMe } from "@/lib/use-me";
import { useZodForm } from "@/lib/use-zod-form";
import { cn } from "@/lib/utils";

export interface Receipt {
  id: string;
  receipt_no: string;
  kind: "normal" | "emi" | "emi_finance";
  received_at: string;
  total_paise: number;
  note: string | null;
  treatment_id: string | null;
  treatment: string | null;
  bill_no: string | null;
  ip_number: string | null;
  emi_provider: string | null;
  emi_approved_paise: number | null;
  emi_down_paise: number | null;
  agreed_paise: number | null;
  emi_plan_id: string | null;
  received_by_name: string | null;
  cancelled_at: string | null;
  lines: { mode: string; mode_code: string; amount_paise: number; reference: string | null }[];
}

/**
 * Payment receipts (owner 04/12/2026): every "Receive payment" with its number, day, what it was for
 * and how it was paid. Print one; an EMI plan takes the finance company's money ("Finance received");
 * an admin can cancel a receipt typed by mistake.
 */
export function ReceiptsList({ patientId, treatmentId }: { patientId: string; treatmentId?: string }) {
  const t = useTranslations("receipts");
  const me = useMe();
  const queryClient = useQueryClient();
  const [dialog, setDialog] = useState<{ kind: "finance" | "cancel"; receipt: Receipt } | null>(null);
  const list = useQuery({
    queryKey: ["patient_receipts", patientId, treatmentId ?? null],
    queryFn: () => rpc<Receipt[]>("patient_receipts", { p_patient_id: patientId, p_treatment_id: treatmentId ?? null }),
  });
  const plans = (list.data ?? []).filter((r) => r.kind === "emi" && !r.cancelled_at);
  const financeIn = (planId: string) =>
    (list.data ?? []).filter((r) => r.kind === "emi_finance" && !r.cancelled_at && r.emi_plan_id === planId);
  const pendingOf = (r: Receipt) =>
    Math.max(
      (r.emi_approved_paise ?? 0) -
        (r.emi_down_paise ?? 0) -
        r.lines.filter((l) => l.mode_code === "emi_finance").reduce((s, l) => s + l.amount_paise, 0) -
        financeIn(r.id).reduce((s, f) => s + f.total_paise, 0),
      0,
    );
  const done = () => {
    setDialog(null);
    for (const key of ["patient_receipts", "patient_treatments", "patient_balance", "patient_dues", "patient_timeline", "treatment_payments"])
      void queryClient.invalidateQueries({ queryKey: [key] });
  };
  return (
    <Card className="flex flex-col gap-3" data-testid="receipts">
      <CardTitle>{t("title")}</CardTitle>
      <Table>
        <THead>
          <tr>
            <TH>{t("no")}</TH>
            <TH>{t("date")}</TH>
            <TH>{t("for")}</TH>
            <TH>{t("paidBy")}</TH>
            <TH className="text-right">{t("amount")}</TH>
            <TH>
              <span className="sr-only">{t("actions")}</span>
            </TH>
          </tr>
        </THead>
        <tbody>
          {list.isPending && <RowSkeletons asRow rows={2} cols={6} />}
          {list.data && list.data.length === 0 && <EmptyRow colSpan={6}>{t("none")}</EmptyRow>}
          {(list.data ?? []).map((r) => {
            const pending = r.kind === "emi" && !r.cancelled_at ? pendingOf(r) : 0;
            return (
              <TR key={r.id} className={cn(r.cancelled_at && "text-text-secondary")}>
                <TD className="whitespace-nowrap tabular-nums">
                  <span className={cn(r.cancelled_at && "line-through")}>{r.receipt_no}</span>
                  {r.cancelled_at && <StatusBadge kind="critical" label={t("cancelled")} className="ml-2" />}
                </TD>
                <TD className="whitespace-nowrap">{formatDateTime(new Date(r.received_at))}</TD>
                <TD>
                  {[r.treatment, r.bill_no ? t("billNo", { no: r.bill_no }) : null, r.ip_number ? t("ip", { no: r.ip_number }) : null]
                    .filter(Boolean)
                    .join(" · ") || t("general")}
                  {r.kind === "emi" && (
                    <span className="block text-[0.9rem] text-text-secondary">
                      {t("emiLine", {
                        provider: r.emi_provider ?? "",
                        approved: formatINR(r.emi_approved_paise ?? 0),
                        down: formatINR(r.emi_down_paise ?? 0),
                      })}
                      {pending > 0 && ` · ${t("financePending", { amount: formatINR(pending) })}`}
                    </span>
                  )}
                  {r.kind === "emi_finance" && <span className="block text-[0.9rem] text-text-secondary">{t("financeLine", { provider: r.emi_provider ?? "" })}</span>}
                </TD>
                <TD>{r.lines.map((l) => `${l.mode} ${formatINR(l.amount_paise)}${l.reference ? ` (${l.reference})` : ""}`).join(", ")}</TD>
                <TD className="text-right font-medium tabular-nums">{formatINR(r.total_paise)}</TD>
                <TD className="whitespace-nowrap text-right">
                  <Button asChild variant="ghost" aria-label={t("printOne", { no: r.receipt_no })}>
                    <a href={`/print/receipt/${r.id}`} target="_blank" rel="noopener">
                      <Printer aria-hidden />
                      {t("print")}
                    </a>
                  </Button>
                  {pending > 0 && (
                    <Button variant="ghost" onClick={() => setDialog({ kind: "finance", receipt: r })}>
                      <BadgeIndianRupee aria-hidden />
                      {t("financeReceived")}
                    </Button>
                  )}
                  {me?.role === "admin" && !r.cancelled_at && (
                    <Button variant="ghost" aria-label={t("cancelOne", { no: r.receipt_no })} onClick={() => setDialog({ kind: "cancel", receipt: r })}>
                      <CircleX aria-hidden />
                    </Button>
                  )}
                </TD>
              </TR>
            );
          })}
        </tbody>
      </Table>
      {plans.length > 0 && <p className="text-[0.9rem] text-text-secondary">{t("emiHint")}</p>}
      <Dialog open={dialog !== null} onOpenChange={(o) => !o && setDialog(null)}>
        {dialog?.kind === "finance" && <FinanceDialog plan={dialog.receipt} pending={pendingOf(dialog.receipt)} onDone={done} />}
        {dialog?.kind === "cancel" && <CancelDialog receipt={dialog.receipt} onDone={done} />}
      </Dialog>
    </Card>
  );
}

function FinanceDialog({ plan, pending, onDone }: { plan: Receipt; pending: number; onDone: () => void }) {
  const t = useTranslations("receipts");
  const { saved, failed } = useFeedback();
  const today = istDateString(new Date());
  const [day, setDay] = useState(today);
  const [amount, setAmount] = useState<number | null>(pending);
  const [reference, setReference] = useState("");
  const [clientId] = useState(newId);
  const [schema] = useState(() => financeReceivedSchema(pending));
  const checks = useZodForm(schema);
  const save = useMutation({
    mutationFn: (d: { day: string; amount: number; reference: string | null }) =>
      rpc("emi_finance_received", { p_plan_id: plan.id, p_received_on: d.day, p_amount_paise: d.amount, p_reference: d.reference, p_client_id: clientId }),
    onSuccess: (_, d) => (saved(t("financeSaved", { amount: formatINR(d.amount) })), onDone()),
    onError: (e) => (asAppError(e).code === "over_allocated" ? checks.setError("amount", "receipts.financeTooMuch") : failed(e)),
  });
  return (
    <DialogContent
      title={t("financeTitle", { provider: plan.emi_provider ?? "" })}
      description={t("financePendingLong", { amount: formatINR(pending), no: plan.receipt_no })}
      footer={
        <Button
          disabled={save.isPending}
          onClick={() => {
            const d = checks.validate({ day, amount, reference });
            if (d) save.mutate(d);
          }}
        >
          <BadgeIndianRupee aria-hidden />
          {t("financeSave")}
        </Button>
      }
    >
      <div className="grid gap-3 sm:grid-cols-3">
        <Field label={t("receivedOn")} error={checks.error("day")}>
          {(a) => <DatePicker {...a} value={day} max={today} onChange={(v) => (setDay(v), checks.clear("day"))} />}
        </Field>
        <Field label={t("amount")} error={checks.error("amount")}>
          {(a) => <MoneyInput {...a} value={amount} onChange={(v) => (setAmount(v), checks.clear("amount"))} />}
        </Field>
        <Field label={t("reference")} hint={t("referenceHint")} error={checks.error("reference")}>
          {(a) => <Input {...a} maxLength={80} value={reference} onChange={(e) => (setReference(e.target.value), checks.clear("reference"))} />}
        </Field>
      </div>
    </DialogContent>
  );
}

function CancelDialog({ receipt, onDone }: { receipt: Receipt; onDone: () => void }) {
  const t = useTranslations("receipts");
  const { saved, failed } = useFeedback();
  const [reason, setReason] = useState("");
  const checks = useZodForm(cancelReceiptSchema);
  const cancel = useMutation({
    mutationFn: (d: { reason: string }) => rpc("cancel_receipt", { p_id: receipt.id, p_reason: d.reason }),
    onSuccess: () => (saved(t("cancelledSaved", { no: receipt.receipt_no })), onDone()),
    onError: failed,
  });
  return (
    <DialogContent
      title={t("cancelTitle", { no: receipt.receipt_no })}
      description={t("cancelHint")}
      footer={
        <Button
          variant="danger"
          disabled={cancel.isPending}
          onClick={() => {
            const d = checks.validate({ reason });
            if (d) cancel.mutate(d);
          }}
        >
          <CircleX aria-hidden />
          {t("cancelButton")}
        </Button>
      }
    >
      <Field label={t("reason")} error={checks.error("reason")}>
        {(a) => <Textarea {...a} rows={2} maxLength={300} value={reason} onChange={(e) => (setReason(e.target.value), checks.clear("reason"))} />}
      </Field>
    </DialogContent>
  );
}
