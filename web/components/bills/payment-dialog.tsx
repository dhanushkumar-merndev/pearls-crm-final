"use client";

import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { CirclePlus, IndianRupee, Trash2 } from "lucide-react";
import { useTranslations } from "next-intl";
import { useState } from "react";
import { formatINR, istDateString } from "@pearl/shared";
import { MoneyInput } from "@/components/forms/money-input";
import { LibraryCombobox, type LibraryItem } from "@/components/library-combobox";
import type { Treatment } from "@/components/treatments/treatments-tab";
import { Button } from "@/components/ui/button";
import { DatePicker } from "@/components/ui/date-picker";
import { DialogContent } from "@/components/ui/dialog";
import { Checkbox, Field, Select } from "@/components/ui/form";
import { Input } from "@/components/ui/input";
import { asAppError, newId, rpc } from "@/lib/rpc";
import { receivePaymentSchema } from "@/lib/schemas/billing";
import { useFeedback } from "@/lib/use-feedback";
import { useZodForm } from "@/lib/use-zod-form";
import { cn } from "@/lib/utils";

type Part = "down" | "remaining";
type Row = { key: string; mode: LibraryItem | null; amount: number | null; reference: string; part?: Part };
const blankRow = (amount: number | null = null, part?: Part): Row => ({ key: newId(), mode: null, amount, reference: "", ...(part ? { part } : {}) });
const PART_ORDER: Record<Part, number> = { down: 0, remaining: 1 };

/**
 * Receive payment (owner 04/12/2026): what the money is for (a treatment, this bill, or nothing in
 * particular), the day it came (a past day allowed), one or more modes (UPI + cash …), or EMI for a
 * treatment: finance company, approved amount, down payment → finance pays approved − down;
 * remaining = agreed − approved is paid by the patient now or later. Every save makes a receipt to
 * print. A refund of the advance stays a single mode, and can say which treatment it comes from.
 *
 * EMI "Paid by" (owner 05/12/2026): the down payment's row appears by itself as soon as it is typed —
 * only its mode is chosen (it can be split over modes); the remaining gets rows only when the patient
 * pays it now. Each row tells the server which part it pays.
 */
export function PaymentDialog({
  patientId,
  bill,
  forTreatment,
  onDone,
}: {
  patientId: string;
  /** Paying a bill: its id and what it still owes (and its treatment, if any). */
  bill?: { id: string; bill_no: string | null; outstanding_paise: number; treatment_id?: string | null };
  /** Opened from a treatment card. */
  forTreatment?: { id: string; name: string };
  onDone: (receiptId?: string) => void;
}) {
  const t = useTranslations("payment");
  const queryClient = useQueryClient();
  const { saved, failed } = useFeedback();
  const today = istDateString(new Date());
  const [kind, setKind] = useState<"payment" | "refund">("payment");
  const [treatment, setTreatment] = useState(forTreatment?.id ?? bill?.treatment_id ?? "");
  const [receivedOn, setReceivedOn] = useState(today);
  const [rows, setRows] = useState<Row[]>(() => [blankRow(bill ? bill.outstanding_paise : null)]);
  const [note, setNote] = useState("");
  const [emi, setEmi] = useState(false);
  const [provider, setProvider] = useState("");
  const [approved, setApproved] = useState<number | null>(null);
  const [down, setDown] = useState<number | null>(null);
  const [financePaid, setFinancePaid] = useState(false);
  const [restNow, setRestNow] = useState(false);
  const [clientId] = useState(newId);

  // The patient's treatments (the Care tab's cache): which one this money is for, and its money.
  const treatments = useQuery({
    queryKey: ["patient_treatments", patientId],
    queryFn: () => rpc<Treatment[]>("patient_treatments_list", { p_patient_id: patientId }),
  });
  // A payment goes to an open treatment; a refund may come from any treatment that wasn't cancelled.
  const choices = (treatments.data ?? []).filter((x) =>
    kind === "refund" ? x.status !== "cancelled" || x.id === treatment : x.status === "active" || x.status === "on_hold" || x.id === treatment,
  );
  const tr = (treatments.data ?? []).find((x) => x.id === treatment) ?? null;
  const agreed = tr ? (tr.agreed_price_paise ?? (tr.pricing === "package" ? tr.package_price_paise : null)) : null;
  const canEmi = kind === "payment" && !bill && tr !== null && !tr.emi;

  const outstanding = bill ? bill.outstanding_paise : null;
  const schema = receivePaymentSchema({ outstanding, agreed });
  const checks = useZodForm(schema);
  const paying = rows.reduce((s, r) => s + (r.amount ?? 0), 0);
  const finance = emi && approved !== null ? Math.max(approved - (down ?? 0), 0) : 0;
  const remaining = emi && approved !== null && agreed !== null ? Math.max(agreed - approved, 0) : null;
  // EMI: the rows follow the plan — the down payment always (in full, now), the remaining when paid now.
  const syncEmiRows = (nextDown: number | null, nextRestNow: boolean, rest: number | null) =>
    setRows((rs) => {
      let out = rs.filter((r) => r.part);
      const downRows = out.filter((r) => r.part === "down");
      if (!nextDown) out = out.filter((r) => r.part !== "down");
      else if (downRows.length === 0) out = [blankRow(nextDown, "down"), ...out];
      else if (downRows.length === 1) out = out.map((r) => (r.part === "down" ? { ...r, amount: nextDown } : r));
      const restRows = out.filter((r) => r.part === "remaining");
      if (!nextRestNow) out = out.filter((r) => r.part !== "remaining");
      else if (restRows.length === 0) out = [...out, blankRow(rest || null, "remaining")];
      else if (restRows.length === 1 && rest !== null) out = out.map((r) => (r.part === "remaining" ? { ...r, amount: rest || null } : r));
      return [...out].sort((a, b) => PART_ORDER[a.part!] - PART_ORDER[b.part!]);
    });
  const remainingFor = (ap: number | null) => (ap !== null && agreed !== null ? Math.max(agreed - ap, 0) : null);
  const leaveEmi = () => {
    setEmi(false);
    setRestNow(false);
    setRows([blankRow()]);
  };
  const addRow = (part?: Part, amount: number | null = null) =>
    setRows((rs) => {
      if (rs.length >= 10) return rs;
      if (!part) return [...rs, blankRow(amount)];
      const last = rs.map((r) => r.part).lastIndexOf(part);
      const at = last === -1 ? rs.length : last + 1;
      return [...rs.slice(0, at), blankRow(amount, part), ...rs.slice(at)];
    });
  const downSum = rows.reduce((sum, r) => sum + (r.part === "down" ? (r.amount ?? 0) : 0), 0);
  const setRow = (key: string, patch: Partial<Row>, i: number) => {
    setRows((rs) => rs.map((r) => (r.key === key ? { ...r, ...patch } : r)));
    checks.clear(`rows.${i}.mode`);
    checks.clear(`rows.${i}.amount`);
  };

  const pay = useMutation({
    mutationFn: async (d: ReturnType<typeof schema.parse>) => {
      const lines = d.rows.filter((r) => r.amount && r.mode);
      if (d.kind === "refund") {
        await rpc("add_payment", {
          p_payment: {
            patient_id: patientId,
            kind: "refund",
            mode_id: lines[0]!.mode!,
            amount_paise: lines[0]!.amount,
            reference: lines[0]!.reference,
            note: d.note,
            ...(d.treatment ? { treatment_id: d.treatment } : {}),
          },
          p_client_id: clientId,
        });
        return { id: undefined, total: lines[0]!.amount! };
      }
      const r = await rpc<{ id: string; total_paise: number }>("receive_payment", {
        p: {
          patient_id: patientId,
          ...(d.treatment ? { treatment_id: d.treatment } : {}),
          ...(bill ? { bill_id: bill.id } : {}),
          received_on: d.received_on,
          note: d.note,
          splits: lines.map((x) => ({ mode_id: x.mode, amount_paise: x.amount, reference: x.reference, ...(d.emi && x.part ? { part: x.part } : {}) })),
          ...(d.emi && !bill
            ? { emi: { provider: d.provider, approved_paise: d.approved, down_paise: d.down ?? 0, finance_paid: d.finance_paid } }
            : {}),
        },
        p_client_id: clientId,
      });
      return { id: r.id, total: r.total_paise };
    },
    onSuccess: (r) => {
      saved(kind === "refund" ? t("saved.refund", { amount: formatINR(r.total) }) : t("receiptSaved", { amount: formatINR(r.total) }));
      for (const key of ["bill", "bills", "patient_balance", "patient_dues", "patient_timeline", "patient_treatments", "patient_receipts", "treatment_payments"])
        void queryClient.invalidateQueries({ queryKey: [key] });
      onDone(r.id);
    },
    onError: (e) => {
      const code = asAppError(e).code;
      if (code === "over_allocated") return checks.setError(`rows.${rows.length - 1}.amount`, "errors.over_allocated");
      if (code === "emi_over_agreed") return checks.setError("approved", "payment.emiOverAgreed");
      if (code === "emi_down_over_approved") return checks.setError("down", "payment.downOverApproved");
      if (code === "emi_down_unpaid") return checks.setError(`rows.${Math.max(rows.findIndex((r) => r.part === "down"), 0)}.amount`, "payment.downMustMatch");
      if (code === "emi_remaining_over")
        return checks.setError(`rows.${Math.max(rows.findIndex((r) => r.part === "remaining"), 0)}.amount`, "payment.remainingTooMuch");
      failed(e);
    },
  });

  // One "Paid by" line: mode, amount, reference, remove.
  const rowFields = (r: Row, i: number, removable: boolean) => (
    <div key={r.key} className="grid gap-3 sm:grid-cols-[1fr_1fr_1fr_auto] sm:items-start" data-part={r.part}>
      <Field label={t("mode")} error={checks.error(`rows.${i}.mode`)}>
        {(a) => <LibraryCombobox {...a} kind="payment_mode" value={r.mode} onChange={(m) => setRow(r.key, { mode: m }, i)} />}
      </Field>
      <Field label={t("amount")} error={checks.error(`rows.${i}.amount`)}>
        {(a) => <MoneyInput {...a} value={r.amount} onChange={(v) => setRow(r.key, { amount: v }, i)} />}
      </Field>
      <Field label={t("reference")} hint={t("referenceHint")} error={checks.error(`rows.${i}.reference`)}>
        {(a) => <Input {...a} maxLength={80} value={r.reference} onChange={(e) => setRow(r.key, { reference: e.target.value }, i)} />}
      </Field>
      <Button
        variant="ghost"
        className="sm:mt-7"
        aria-label={t("removeMode")}
        disabled={!removable}
        onClick={() => setRows((rs) => rs.filter((x) => x.key !== r.key))}
      >
        <Trash2 aria-hidden />
      </Button>
    </div>
  );

  return (
    <DialogContent
      wide
      title={bill ? t("titleBill", { no: bill.bill_no ?? "" }) : forTreatment ? t("titleTreatment", { name: forTreatment.name }) : t("title")}
      description={bill ? t("outstanding", { amount: formatINR(bill.outstanding_paise) }) : undefined}
      footer={
        <Button
          disabled={pay.isPending}
          onClick={() => {
            const d = checks.validate({
              kind,
              treatment,
              received_on: receivedOn,
              rows,
              note,
              emi: canEmi && emi,
              provider,
              approved,
              down,
              finance_paid: financePaid,
            });
            if (d) pay.mutate(d);
          }}
        >
          <IndianRupee aria-hidden />
          {kind === "refund" ? t("button.refund") : t("receive", { amount: formatINR(paying + (emi && financePaid ? finance : 0)) })}
        </Button>
      }
    >
      <div className="flex flex-col gap-4">
        <div className="grid gap-3 sm:grid-cols-3">
          {!bill && (
            <Field label={t("kind")}>
              {(a) => (
                <Select {...a} value={kind} onChange={(e) => (setKind(e.target.value as typeof kind), leaveEmi(), checks.clearAll())}>
                  <option value="payment">{t("kinds.receive")}</option>
                  <option value="refund">{t("kinds.refund")}</option>
                </Select>
              )}
            </Field>
          )}
          {!bill && !forTreatment && (
            <Field
              label={kind === "refund" ? t("refundFrom") : t("for")}
              hint={kind === "refund" ? t("refundFromHint") : t("forHint")}
              error={checks.error("treatment")}
            >
              {(a) => (
                <Select {...a} value={treatment} onChange={(e) => (setTreatment(e.target.value), leaveEmi(), checks.clear("treatment"))}>
                  <option value="">{kind === "refund" ? t("refundGeneral") : t("forGeneral")}</option>
                  {choices.map((x) => (
                    <option key={x.id} value={x.id}>
                      {t("forTreatment", { name: x.name })}
                    </option>
                  ))}
                </Select>
              )}
            </Field>
          )}
          {kind === "payment" && (
            <Field label={t("receivedOn")} hint={t("receivedOnHint")} error={checks.error("received_on")}>
              {(a) => <DatePicker {...a} value={receivedOn} max={today} onChange={(v) => (setReceivedOn(v), checks.clear("received_on"))} />}
            </Field>
          )}
        </div>

        {tr && kind === "payment" && (
          <p className="flex flex-wrap gap-x-4 gap-y-1 rounded-xl border border-border p-3 text-[0.95rem]" data-testid="payment-treatment-money">
            {agreed !== null && <span>{t("agreedAmount", { amount: formatINR(agreed) })}</span>}
            <span>{t("paidSoFar", { amount: formatINR(tr.paid_paise ?? 0) })}</span>
            <span className={tr.due_paise ? "font-semibold" : undefined}>{t("dueNow", { amount: formatINR(tr.due_paise ?? 0) })}</span>
            {tr.emi && (
              <span>
                {t("emiExisting", {
                  provider: tr.emi.provider,
                  approved: formatINR(tr.emi.approved_paise),
                  pending: formatINR(tr.emi_pending_paise ?? 0),
                })}
              </span>
            )}
          </p>
        )}

        {canEmi && (
          <Checkbox
            label={t("emi")}
            hint={t("emiHint")}
            checked={emi}
            onChange={(e) => {
              checks.clearAll();
              if (!e.target.checked) return leaveEmi();
              setEmi(true);
              setRows([]);
              syncEmiRows(down, restNow, remainingFor(approved));
            }}
          />
        )}
        {canEmi && emi && (
          <fieldset className="flex flex-col gap-3 rounded-xl border border-border p-3" data-testid="emi-box">
            <legend className="px-1 font-medium">{t("emiTitle")}</legend>
            <div className="grid gap-3 sm:grid-cols-3">
              <Field label={t("emiProvider")} hint={t("emiProviderHint")} error={checks.error("provider")}>
                {(a) => <Input {...a} maxLength={120} value={provider} onChange={(e) => (setProvider(e.target.value), checks.clear("provider"))} />}
              </Field>
              <Field label={t("emiApproved")} error={checks.error("approved")}>
                {(a) => (
                  <MoneyInput
                    {...a}
                    value={approved}
                    onChange={(v) => {
                      setApproved(v);
                      checks.clear("approved");
                      syncEmiRows(down, restNow, remainingFor(v));
                    }}
                  />
                )}
              </Field>
              <Field label={t("emiDown")} hint={t("emiDownHint")} error={checks.error("down")}>
                {(a) => (
                  <MoneyInput
                    {...a}
                    value={down}
                    onChange={(v) => {
                      setDown(v);
                      checks.clear("down");
                      syncEmiRows(v, restNow, remaining);
                    }}
                  />
                )}
              </Field>
            </div>
            <dl className="grid gap-x-8 gap-y-1.5 rounded-xl bg-surface-container-high p-3 text-[0.95rem] sm:grid-cols-2" data-testid="emi-sums">
              {[
                agreed !== null ? ([t("emiAgreed"), formatINR(agreed)] as const) : null,
                [t("emiApproved"), approved === null ? "—" : formatINR(approved)] as const,
                [t("emiDownNow"), formatINR(down ?? 0)] as const,
                [t("emiFinance"), formatINR(finance)] as const,
                [t("emiRemaining"), remaining === null ? "—" : formatINR(remaining)] as const,
                [t("emiPatientToday"), formatINR(paying)] as const,
              ]
                .filter((x) => x !== null)
                .map(([label, value], i, all) => (
                  <div key={label} className={cn("flex justify-between gap-2", i === all.length - 1 && "font-semibold")}>
                    <dt className={i === all.length - 1 ? undefined : "text-text-secondary"}>{label}</dt>
                    <dd className="tabular-nums">{value}</dd>
                  </div>
                ))}
            </dl>
            <Checkbox label={t("emiFinancePaid")} hint={t("emiFinancePaidHint")} checked={financePaid} onChange={(e) => setFinancePaid(e.target.checked)} />
          </fieldset>
        )}

        {canEmi && emi ? (
          <>
            {(down ?? 0) > 0 && (
              <div className="flex flex-col gap-2" data-testid="emi-down-rows">
                <p className="font-medium">{t("downTitle", { amount: formatINR(down ?? 0) })}</p>
                <p className="text-[0.9rem] text-text-secondary">{t("downHow")}</p>
                {rows.map((r, i) => r.part === "down" && rowFields(r, i, rows.filter((x) => x.part === "down").length > 1))}
                {rows.length < 10 && (
                  <Button variant="ghost" className="self-start" onClick={() => addRow("down", Math.max((down ?? 0) - downSum, 0) || null)}>
                    <CirclePlus aria-hidden />
                    {t("splitDown")}
                  </Button>
                )}
              </div>
            )}
            {(remaining === null || remaining > 0) && (
              <div className="flex flex-col gap-2" data-testid="emi-rest-rows">
                <Checkbox
                  label={remaining === null ? t("restNowUnknown") : t("restNow", { amount: formatINR(remaining) })}
                  hint={t("restNowHint")}
                  checked={restNow}
                  onChange={(e) => {
                    setRestNow(e.target.checked);
                    syncEmiRows(down, e.target.checked, remaining);
                  }}
                />
                {rows.map((r, i) => r.part === "remaining" && rowFields(r, i, rows.filter((x) => x.part === "remaining").length > 1))}
                {restNow && rows.length < 10 && (
                  <Button variant="ghost" className="self-start" onClick={() => addRow("remaining")}>
                    <CirclePlus aria-hidden />
                    {t("addMode")}
                  </Button>
                )}
              </div>
            )}
          </>
        ) : (
          <>
            <p className="font-medium">{kind === "refund" ? t("refundHow") : t("paidBy")}</p>
            {rows.map((r, i) => rowFields(r, i, rows.length > 1))}
            {kind === "payment" && rows.length < 10 && (
              <Button variant="ghost" className="self-start" onClick={() => addRow()}>
                <CirclePlus aria-hidden />
                {t("addMode")}
              </Button>
            )}
          </>
        )}
        <Field label={t("note")} error={checks.error("note")}>
          {(a) => <Input {...a} maxLength={300} value={note} onChange={(e) => (setNote(e.target.value), checks.clear("note"))} />}
        </Field>
      </div>
    </DialogContent>
  );
}
