"use client";

import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { Save } from "lucide-react";
import { useTranslations } from "next-intl";
import { useState } from "react";
import { formatDateTime, formatINR } from "@pearl/shared";
import { MoneyInput } from "@/components/forms/money-input";
import { LibraryCombobox, type LibraryItem } from "@/components/library-combobox";
import { Button } from "@/components/ui/button";
import { DialogContent } from "@/components/ui/dialog";
import { Field, Textarea } from "@/components/ui/form";
import { Input } from "@/components/ui/input";
import { RowSkeletons } from "@/components/ui/skeletons";
import { rpc } from "@/lib/rpc";
import { editPaymentSchema } from "@/lib/schemas/billing";
import { useFeedback } from "@/lib/use-feedback";
import { useZodForm } from "@/lib/use-zod-form";

type Snapshot = { mode: string; amount_paise: number; reference: string | null };
interface PaymentDetail {
  id: string;
  patient_id: string;
  received_at: string;
  mode: LibraryItem;
  amount_paise: number;
  reference: string | null;
  receipt_no: string | null;
  bills: { bill_id: string; bill_no: string | null; amount_paise: number }[];
  max_paise: number | null;
  amount_locked: boolean;
  mode_locked: boolean;
  history: { changed_at: string; by: string | null; reason: string; before: Snapshot; after: Snapshot }[];
}

/**
 * Edit a payment (owner 09/12/2026: "a bill paid ₹200 cash, change it to ₹500 UPI, same bill"):
 * reception / admin change its mode, amount and reference with a reason. Same bill, same receipt
 * number, same date; the database keeps the old values and checks the bill's limit.
 */
export function EditPaymentDialog({ paymentId, onDone }: { paymentId: string; onDone: () => void }) {
  const t = useTranslations("editPayment");
  const detail = useQuery({
    queryKey: ["payment_detail", paymentId],
    queryFn: () => rpc<PaymentDetail>("payment_detail", { p_payment_id: paymentId }),
    staleTime: 0,
  });
  if (!detail.data) {
    return (
      <DialogContent title={t("title")}>
        <RowSkeletons rows={3} />
      </DialogContent>
    );
  }
  return <EditForm p={detail.data} onDone={onDone} />;
}

function EditForm({ p, onDone }: { p: PaymentDetail; onDone: () => void }) {
  const t = useTranslations("editPayment");
  const queryClient = useQueryClient();
  const { saved, failed } = useFeedback();
  const [mode, setMode] = useState<LibraryItem | null>(p.mode);
  const [amount, setAmount] = useState<number | null>(p.amount_paise);
  const [reference, setReference] = useState(p.reference ?? "");
  const [reason, setReason] = useState("");
  const [schema] = useState(() => editPaymentSchema(p.max_paise));
  const checks = useZodForm(schema);
  const save = useMutation({
    mutationFn: (d: { mode: string; amount: number; reference: string | null; reason: string }) =>
      rpc<PaymentDetail>("edit_payment", {
        p_payment_id: p.id,
        p: { mode_id: d.mode, amount_paise: d.amount, reference: d.reference ?? "" },
        p_reason: d.reason,
      }),
    onSuccess: (res) => {
      saved(t("saved", { amount: formatINR(res.amount_paise) }));
      // Everything that shows this patient's money.
      for (const key of ["bill", "bill_view", "bill_payments", "patient_balance", "patient_dues", "patient_timeline", "patient_receipts", "patient_treatments", "treatment_payments", "bills"])
        void queryClient.invalidateQueries({ queryKey: [key] });
      onDone();
    },
    onError: failed,
  });
  const unchanged = mode?.id === p.mode.id && amount === p.amount_paise && reference.trim() === (p.reference ?? "");
  const submit = () => {
    const d = checks.validate({ mode, amount, reference, reason });
    if (d) save.mutate(d);
  };
  const line = (s: Snapshot) => `${formatINR(s.amount_paise)} · ${s.mode}${s.reference ? ` · ${s.reference}` : ""}`;
  return (
    <DialogContent
      title={t("title")}
      description={t("description", { date: formatDateTime(new Date(p.received_at)) })}
      footer={
        <Button disabled={save.isPending || unchanged} onClick={submit} title={unchanged ? t("noChange") : undefined}>
          <Save aria-hidden />
          {t("save")}
        </Button>
      }
    >
      <div className="flex flex-col gap-3">
        {(p.receipt_no || p.bills.length > 0) && (
          <p className="text-[0.95rem] text-text-secondary">
            {p.receipt_no && t("receipt", { no: p.receipt_no })}
            {p.receipt_no && p.bills.length > 0 && " · "}
            {p.bills.length > 0 && `${t("paidBills")}: ${p.bills.map((b) => b.bill_no ?? "—").join(", ")}`}
          </p>
        )}
        <Field label={t("mode")} error={checks.error("mode")}>
          {(a) => (
            <LibraryCombobox {...a} kind="payment_mode" value={mode} disabled={p.mode_locked} onChange={(m) => (setMode(m), checks.clear("mode"))} />
          )}
        </Field>
        <Field
          label={t("amount")}
          hint={p.amount_locked ? t("lockedHint") : p.max_paise !== null ? t("maxHint", { amount: formatINR(p.max_paise) }) : undefined}
          error={checks.error("amount")}
        >
          {(a) => <MoneyInput {...a} value={amount} disabled={p.amount_locked} onChange={(v) => (setAmount(v), checks.clear("amount"))} />}
        </Field>
        <Field label={t("reference")} hint={t("referenceHint")} error={checks.error("reference")}>
          {(a) => <Input {...a} maxLength={80} value={reference} onChange={(e) => (setReference(e.target.value), checks.clear("reference"))} />}
        </Field>
        <Field label={t("reason")} error={checks.error("reason")}>
          {(a) => <Textarea {...a} rows={2} maxLength={300} value={reason} onChange={(e) => (setReason(e.target.value), checks.clear("reason"))} />}
        </Field>
        {p.history.length > 0 && (
          <div className="flex flex-col gap-1" data-testid="payment-history-changes">
            <p className="text-[0.95rem] font-medium">{t("history")}</p>
            <ul className="flex flex-col gap-1 text-[0.9rem] text-text-secondary">
              {p.history.map((h, i) => (
                <li key={i}>
                  {t("historyLine", { when: formatDateTime(new Date(h.changed_at)), by: h.by ?? "—", before: line(h.before), after: line(h.after) })}
                  <span className="block">{h.reason}</span>
                </li>
              ))}
            </ul>
          </div>
        )}
      </div>
    </DialogContent>
  );
}
