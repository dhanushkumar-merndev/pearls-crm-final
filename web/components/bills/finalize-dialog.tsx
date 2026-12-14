"use client";

import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { CheckCheck, CircleAlert, CirclePlus, Trash2 } from "lucide-react";
import { useTranslations } from "next-intl";
import { useState } from "react";
import type { z } from "zod";
import { formatINR } from "@pearl/shared";
import { MoneyInput } from "@/components/forms/money-input";
import { LibraryCombobox, type LibraryItem } from "@/components/library-combobox";
import type { Treatment } from "@/components/treatments/treatments-tab";
import { Button } from "@/components/ui/button";
import { DialogContent } from "@/components/ui/dialog";
import { Checkbox, Field, Textarea } from "@/components/ui/form";
import { Input } from "@/components/ui/input";
import { asAppError, newId, rpc } from "@/lib/rpc";
import { finalizeSchema } from "@/lib/schemas/billing";
import { useFeedback } from "@/lib/use-feedback";
import { useZodForm } from "@/lib/use-zod-form";
import { cn } from "@/lib/utils";
import { payable, type Bill } from "./types";

interface PayRow {
  key: string;
  mode: LibraryItem | null;
  amount: number | null;
  reference: string;
}
const blankRow = (amount: number | null = null): PayRow => ({ key: newId(), mode: null, amount, reference: "" });

/**
 * Finalize: the number is taken now. Optional payments (any mix of modes) and advance use.
 *
 * EMI (owner 14/12/2026: "finalise bill no emi why"): a bill of a treatment can start the treatment's EMI
 * plan here — finance company, approved, down payment (in one or more modes), finance paid now or later.
 * A warning says a NEW plan is being made (and that an existing advance may already be this EMI's money).
 * The EMI money that comes now goes into the advance and "Use advance" takes it; the server saves the plan
 * and the bill together (`finalize_bill_emi`), or neither. A treatment that already has a plan shows it.
 */
export function FinalizeDialog({ bill, onDone }: { bill: Bill; onDone: () => void }) {
  const t = useTranslations("bill");
  const tp = useTranslations("payment");
  const queryClient = useQueryClient();
  const { saved, failed } = useFeedback();
  const total = payable(bill);
  // A final bill: what the carried-in bills already received counts (one episode, one balance).
  const due = Math.max(total - bill.received_paise, 0);
  const credit = Math.max(bill.patient_credit_paise ?? 0, 0);
  const [useAdvance, setUseAdvance] = useState<number | null>(Math.min(credit, due) || null);
  const [rows, setRows] = useState<PayRow[]>([blankRow(Math.max(due - Math.min(credit, due), 0) || null)]);
  const [reason, setReason] = useState("");
  const [needsReason, setNeedsReason] = useState(false);
  const [emi, setEmi] = useState(false);
  const [provider, setProvider] = useState("");
  const [approved, setApproved] = useState<number | null>(null);
  const [down, setDown] = useState<number | null>(null);
  const [financePaid, setFinancePaid] = useState(false);
  const [downRows, setDownRows] = useState<PayRow[]>([]);
  const [emiClientId] = useState(newId);

  // The bill's treatment (the Care tab's cache): its agreed amount and any EMI plan it already has.
  const treatments = useQuery({
    queryKey: ["patient_treatments", bill.patient_id],
    queryFn: () => rpc<Treatment[]>("patient_treatments_list", { p_patient_id: bill.patient_id }),
    enabled: !!bill.treatment_id,
  });
  const tr = (treatments.data ?? []).find((x) => x.id === bill.treatment_id) ?? null;
  const agreed = tr ? (tr.agreed_price_paise ?? (tr.pricing === "package" ? tr.package_price_paise : null)) : null;
  const canEmi = tr !== null && !tr.emi && tr.status !== "cancelled";

  const finance = emi && approved !== null ? Math.max(approved - (down ?? 0), 0) : 0;
  const emiNow = emi ? (down ?? 0) + (financePaid ? finance : 0) : 0;
  const advance = credit + emiNow;
  const paid = rows.reduce((s, r) => s + (r.amount ?? 0), 0) + (useAdvance ?? 0);
  const schema = finalizeSchema({ due, credit, needsReason, agreed });
  const checks = useZodForm(schema);

  /** The EMI money now changed: use the advance up to what is due, the rest stays on the counter row. */
  const rebalance = (nextEmiNow: number) => {
    const use = Math.min(credit + nextEmiNow, due);
    setUseAdvance(use || null);
    setRows((rs) => (rs.length === 1 ? [{ ...rs[0]!, amount: Math.max(due - use, 0) || null }] : rs));
    checks.clear("use_advance");
  };
  const emiNowOf = (on: boolean, ap: number | null, dn: number | null, fp: boolean) =>
    on ? (dn ?? 0) + (fp && ap !== null ? Math.max(ap - (dn ?? 0), 0) : 0) : 0;

  const setRow = (i: number, key: string, patch: Partial<PayRow>) => {
    setRows((rs) => rs.map((x) => (x.key === key ? { ...x, ...patch } : x)));
    for (const f of Object.keys(patch)) checks.clear(`rows.${i}.${f}`);
  };
  const setDownRow = (i: number, key: string, patch: Partial<PayRow>) => {
    setDownRows((rs) => rs.map((x) => (x.key === key ? { ...x, ...patch } : x)));
    for (const f of Object.keys(patch)) checks.clear(`down_rows.${i}.${f}`);
  };

  const finalize = useMutation({
    mutationFn: (d: z.output<typeof schema>) => {
      const common = {
        p_bill_id: bill.id,
        p_version: bill.version,
        p_payments: d.rows
          .filter((r) => (r.amount ?? 0) > 0)
          .map((r) => ({ client_id: r.key, mode_id: r.mode, amount_paise: r.amount, reference: r.reference })),
        p_use_advance_paise: d.use_advance ?? 0,
        p_below_agreed_reason: d.reason,
      };
      if (!d.emi) return rpc<Bill>("finalize_bill", common);
      return rpc<Bill>("finalize_bill_emi", {
        ...common,
        p_emi: {
          splits: d.down_rows
            .filter((r) => (r.amount ?? 0) > 0)
            .map((r) => ({ mode_id: r.mode, amount_paise: r.amount, reference: r.reference, part: "down" })),
          emi: { provider: d.provider, approved_paise: d.approved, down_paise: d.down ?? 0, finance_paid: d.finance_paid },
        },
        p_emi_client_id: emiClientId,
      });
    },
    onSuccess: (b) => {
      saved(t("finalized", { no: b.bill_no ?? "" }));
      for (const key of ["bills", "patient_treatments", "patient_receipts", "treatment_payments", "patient_timeline"])
        void queryClient.invalidateQueries({ queryKey: [key] });
      void queryClient.invalidateQueries({ queryKey: ["patient_balance", bill.patient_id] });
      void queryClient.invalidateQueries({ queryKey: ["patient_dues", bill.patient_id] });
      onDone();
    },
    onError: (e) => {
      const code = asAppError(e).code;
      if (code === "below_agreed_price") {
        setNeedsReason(true);
        return checks.setError("reason", "errors.below_agreed_price");
      }
      if (code === "emi_over_agreed") return checks.setError("approved", "payment.emiOverAgreed");
      if (code === "emi_down_over_approved") return checks.setError("down", "payment.downOverApproved");
      if (code === "emi_down_unpaid") return checks.setError("down_rows.0.amount", "payment.downMustMatch");
      failed(e);
    },
  });

  const payRow = (r: PayRow, i: number, prefix: "rows" | "down_rows", onPatch: (i: number, key: string, p: Partial<PayRow>) => void, onRemove: (() => void) | null) => (
    <div key={r.key} className="grid gap-3 sm:grid-cols-[1fr_1fr_1fr_auto] sm:items-start">
      <Field label={t("mode")} error={checks.error(`${prefix}.${i}.mode`)}>
        {(a) => <LibraryCombobox {...a} kind="payment_mode" value={r.mode} onChange={(m) => onPatch(i, r.key, { mode: m })} />}
      </Field>
      <Field label={t("amount")} error={checks.error(`${prefix}.${i}.amount`)}>
        {(a) => <MoneyInput {...a} value={r.amount} onChange={(v) => onPatch(i, r.key, { amount: v })} />}
      </Field>
      <Field label={t("reference")} hint={t("referenceHint")} error={checks.error(`${prefix}.${i}.reference`)}>
        {(a) => <Input {...a} maxLength={80} value={r.reference} onChange={(e) => onPatch(i, r.key, { reference: e.target.value })} />}
      </Field>
      <Button variant="ghost" className="sm:mt-7" aria-label={t("removePayment")} disabled={!onRemove} onClick={() => onRemove?.()}>
        <Trash2 aria-hidden />
      </Button>
    </div>
  );

  return (
    <DialogContent
      wide
      title={t("finalizeTitle")}
      description={t("finalizeHint", { total: formatINR(total) }) + (bill.received_paise > 0 ? ` ${t("alreadyReceived", { amount: formatINR(bill.received_paise), due: formatINR(due) })}` : "")}
      footer={
        <Button
          disabled={finalize.isPending}
          onClick={() => {
            const d = checks.validate({
              use_advance: useAdvance,
              rows,
              reason,
              emi: canEmi && emi,
              provider,
              approved,
              down,
              finance_paid: financePaid,
              down_rows: downRows,
            });
            if (d) finalize.mutate(d);
          }}
        >
          <CheckCheck aria-hidden />
          {paid >= due ? t("finalizePaid") : paid > 0 ? t("finalizePart", { left: formatINR(due - paid) }) : t("finalizeUnpaid")}
        </Button>
      }
    >
      <div className="flex flex-col gap-4">
        {/* EMI: only a bill of a treatment; one plan per treatment. */}
        {!bill.treatment_id ? (
          <Checkbox label={tp("emi")} hint={t("emiNoTreatment")} checked={false} disabled onChange={() => undefined} data-testid="finalize-emi" />
        ) : tr?.emi ? (
          <p className="rounded-xl border border-border p-3 text-[0.95rem]" data-testid="finalize-emi-existing">
            {tp("emiExisting", { provider: tr.emi.provider, approved: formatINR(tr.emi.approved_paise), pending: formatINR(tr.emi_pending_paise ?? 0) })}{" "}
            {t("emiExistingHint")}
          </p>
        ) : (
          canEmi && (
            <Checkbox
              label={tp("emi")}
              hint={tp("emiHint")}
              checked={emi}
              data-testid="finalize-emi"
              onChange={(e) => {
                const on = e.target.checked;
                setEmi(on);
                checks.clearAll();
                setDownRows(on && down ? [blankRow(down)] : []);
                rebalance(emiNowOf(on, approved, down, financePaid));
              }}
            />
          )
        )}

        {canEmi && emi && (
          <>
            <div role="alert" className="flex gap-3 rounded-xl border border-border bg-surface-container-high p-3 text-[0.95rem]" data-testid="finalize-emi-warning">
              <CircleAlert aria-hidden className="mt-0.5 size-5 shrink-0 text-status-warning" />
              <div className="flex flex-col gap-1">
                <p className="font-medium">{t("emiWarnTitle", { name: tr?.name ?? "" })}</p>
                <p>{t("emiWarnNew")}</p>
                {credit > 0 && <p>{t("emiWarnAdvance", { amount: formatINR(credit) })}</p>}
              </div>
            </div>
            <fieldset className="flex flex-col gap-3 rounded-xl border border-border p-3" data-testid="finalize-emi-box">
              <legend className="px-1 font-medium">{tp("emiTitle")}</legend>
              <div className="grid gap-3 sm:grid-cols-3">
                <Field label={tp("emiProvider")} hint={tp("emiProviderHint")} error={checks.error("provider")}>
                  {(a) => <Input {...a} maxLength={120} value={provider} onChange={(e) => (setProvider(e.target.value), checks.clear("provider"))} />}
                </Field>
                <Field label={tp("emiApproved")} error={checks.error("approved")}>
                  {(a) => (
                    <MoneyInput
                      {...a}
                      value={approved}
                      onChange={(v) => {
                        setApproved(v);
                        checks.clear("approved");
                        rebalance(emiNowOf(true, v, down, financePaid));
                      }}
                    />
                  )}
                </Field>
                <Field label={tp("emiDown")} hint={tp("emiDownHint")} error={checks.error("down")}>
                  {(a) => (
                    <MoneyInput
                      {...a}
                      value={down}
                      onChange={(v) => {
                        setDown(v);
                        checks.clear("down");
                        // The down payment's row follows it while there is one row; split rows are the user's.
                        setDownRows((rs) => (!v ? [] : rs.length === 0 ? [blankRow(v)] : rs.length === 1 ? [{ ...rs[0]!, amount: v }] : rs));
                        rebalance(emiNowOf(true, approved, v, financePaid));
                      }}
                    />
                  )}
                </Field>
              </div>
              <dl className="grid gap-x-8 gap-y-1.5 rounded-xl bg-surface-container-high p-3 text-[0.95rem] sm:grid-cols-2" data-testid="finalize-emi-sums">
                {[
                  agreed !== null ? ([tp("emiAgreed"), formatINR(agreed)] as const) : null,
                  [tp("emiApproved"), approved === null ? "—" : formatINR(approved)] as const,
                  [tp("emiDownNow"), formatINR(down ?? 0)] as const,
                  [tp("emiFinance"), formatINR(finance)] as const,
                  [tp("emiRemaining"), agreed === null || approved === null ? "—" : formatINR(Math.max(agreed - approved, 0))] as const,
                  [t("emiToAdvance"), formatINR(emiNow)] as const,
                ]
                  .filter((x) => x !== null)
                  .map(([label, value], i, all) => (
                    <div key={label} className={cn("flex justify-between gap-2", i === all.length - 1 && "font-semibold")}>
                      <dt className={i === all.length - 1 ? undefined : "text-text-secondary"}>{label}</dt>
                      <dd className="tabular-nums">{value}</dd>
                    </div>
                  ))}
              </dl>
              <Checkbox
                label={tp("emiFinancePaid")}
                hint={tp("emiFinancePaidHint")}
                checked={financePaid}
                onChange={(e) => {
                  setFinancePaid(e.target.checked);
                  checks.clear("down");
                  rebalance(emiNowOf(true, approved, down, e.target.checked));
                }}
              />
              {(down ?? 0) > 0 && (
                <div className="flex flex-col gap-2" data-testid="finalize-emi-down-rows">
                  <p className="font-medium">{tp("downTitle", { amount: formatINR(down ?? 0) })}</p>
                  <p className="text-[0.9rem] text-text-secondary">{tp("downHow")}</p>
                  {downRows.map((r, i) =>
                    payRow(r, i, "down_rows", setDownRow, downRows.length > 1 ? () => setDownRows((rs) => rs.filter((x) => x.key !== r.key)) : null),
                  )}
                  {downRows.length < 10 && (
                    <Button
                      variant="ghost"
                      className="self-start"
                      onClick={() => setDownRows((rs) => [...rs, blankRow(Math.max((down ?? 0) - rs.reduce((s, x) => s + (x.amount ?? 0), 0), 0) || null)])}
                    >
                      <CirclePlus aria-hidden />
                      {tp("splitDown")}
                    </Button>
                  )}
                </div>
              )}
            </fieldset>
          </>
        )}

        {advance > 0 && (
          <Field
            label={t("useAdvance")}
            hint={emiNow > 0 ? t("advanceWithEmi", { amount: formatINR(advance), emi: formatINR(emiNow) }) : t("advanceAvailable", { amount: formatINR(credit) })}
            error={checks.error("use_advance")}
          >
            {(a) => <MoneyInput {...a} value={useAdvance} onChange={(v) => (setUseAdvance(v), checks.clear("use_advance"))} />}
          </Field>
        )}
        <p className="font-medium">{t("paymentsNow")}</p>
        {rows.map((r, i) => payRow(r, i, "rows", setRow, rows.length > 1 ? () => setRows((rs) => rs.filter((x) => x.key !== r.key)) : null))}
        <Button variant="ghost" className="self-start" onClick={() => setRows((rs) => [...rs, blankRow()])}>
          <CirclePlus aria-hidden />
          {t("splitPayment")}
        </Button>
        {paid > due && !checks.hasErrors && <p className="text-bad-text">{t("overpaid")}</p>}
        {(needsReason || (bill.bill_type === "final_bill" && bill.agreed_price_paise !== null)) && (
          <Field label={t("belowAgreedReason")} hint={t("belowAgreedHint", { agreed: formatINR(bill.agreed_price_paise ?? 0) })} error={checks.error("reason")}>
            {(a) => <Textarea {...a} rows={2} maxLength={300} value={reason} onChange={(e) => (setReason(e.target.value), checks.clear("reason"))} />}
          </Field>
        )}
      </div>
    </DialogContent>
  );
}
