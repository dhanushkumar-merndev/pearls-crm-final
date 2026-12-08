"use client";

import { useMutation, useQueryClient } from "@tanstack/react-query";
import { CalendarCheck, CalendarPlus, UserPlus } from "lucide-react";
import Link from "next/link";
import { useTranslations } from "next-intl";
import { useState } from "react";
import { formatDateTime, fromIstDateTimeLocal, istDateString, istDateTimeLocal } from "@pearl/shared";
import { LibraryCombobox, type LibraryItem } from "@/components/library-combobox";
import { PatientPicker, type PatientHit } from "@/components/patients/patient-picker";
import { Button } from "@/components/ui/button";
import { DialogContent } from "@/components/ui/dialog";
import { Checkbox, Field, Select, Textarea } from "@/components/ui/form";
import { DatePicker, TimePicker } from "@/components/ui/date-picker";
import { Input } from "@/components/ui/input";
import { newId, rpc } from "@/lib/rpc";
import { APPT_TYPES, bookSchema, pastBookSchema, walkInSchema } from "@/lib/schemas/appointments";
import { useFeedback } from "@/lib/use-feedback";
import { useZodForm } from "@/lib/use-zod-form";
import { SlotPicker } from "./appointment-actions";

export { APPT_TYPES };

/**
 * Book: patient (or a lead not yet registered) + doctor + day + slot (places left shown) + type.
 * The database enforces capacity.
 */
export function BookDialog({
  doctor: initialDoctor = null,
  date: initialDate,
  slot: initialSlot = null,
  patient: initialPatient = null,
  lead,
  session,
  onDone,
}: {
  doctor?: LibraryItem | null;
  date?: string;
  slot?: string | null;
  patient?: PatientHit | null;
  /** Booking a consultation for a lead (sales): no patient file yet; reception registers on arrival. */
  lead?: { id: string; name: string };
  /** Booking a planned treatment session ("Book next session?"). */
  session?: { treatmentId: string; sessionId: string; label: string };
  onDone: () => void;
}) {
  const t = useTranslations("appt");
  const queryClient = useQueryClient();
  const { saved, failed } = useFeedback();
  const [patient, setPatient] = useState<PatientHit | null>(initialPatient);
  const [doctor, setDoctor] = useState<LibraryItem | null>(initialDoctor);
  const [date, setDate] = useState(initialDate ?? istDateString(new Date()));
  const [slot, setSlot] = useState<string | null>(initialSlot);
  const [type, setType] = useState<(typeof APPT_TYPES)[number]>(session ? "session" : "consultation");
  const [notes, setNotes] = useState("");
  const [confirm, setConfirm] = useState(false);
  // "Already done" (owner 04/12/2026): record a visit / surgery that already happened, on a past day.
  const [past, setPast] = useState(false);
  const [time, setTime] = useState("");
  const [minutes, setMinutes] = useState("");
  const [clientId] = useState(newId);
  const checks = useZodForm(bookSchema);
  const pastChecks = useZodForm(pastBookSchema());
  const err = (k: string) => (past ? pastChecks.error(k) : checks.error(k));
  const clear = (k: string) => (checks.clear(k), pastChecks.clear(k));
  const today = istDateString(new Date());

  const book = useMutation({
    mutationFn: (d: { who: string; doctor: string; slot: string; type: string; notes: string | null; confirm: boolean }) =>
      rpc("book_appointment", {
        p_booking: {
          ...(lead ? { lead_id: d.who } : { patient_id: d.who }),
          doctor_id: d.doctor,
          slot_start: d.slot,
          type: d.type,
          notes: d.notes,
          confirm: d.confirm,
          ...(session ? { treatment_id: session.treatmentId, session_id: session.sessionId } : {}),
        },
        p_client_id: clientId,
      }),
    onSuccess: (_, d) => {
      saved(t("booked", { when: formatDateTime(new Date(d.slot)) }));
      for (const key of ["slot_board", "today_board", "appointments_table", "patient_appointments", "free_slots", "patient_treatments", "sessions_due", "lead_detail", "leads_table"]) {
        void queryClient.invalidateQueries({ queryKey: [key] });
      }
      onDone();
    },
    onError: (e) => {
      failed(e);
      void queryClient.invalidateQueries({ queryKey: ["free_slots"] }); // someone may have taken the place
    },
  });

  const record = useMutation({
    mutationFn: (d: { who: string; doctor: string; date: string; time: string; minutes: number | null; type: string; notes: string | null }) =>
      rpc("record_past_appointment", {
        p: {
          patient_id: d.who,
          doctor_id: d.doctor,
          slot_start: fromIstDateTimeLocal(`${d.date}T${d.time}`),
          minutes: d.minutes,
          type: d.type,
          notes: d.notes,
          ...(session ? { treatment_id: session.treatmentId, session_id: session.sessionId } : {}),
        },
        p_client_id: clientId,
      }),
    onSuccess: (_, d) => {
      saved(t("recordedDone", { when: formatDateTime(new Date(fromIstDateTimeLocal(`${d.date}T${d.time}`)!)) }));
      for (const key of ["slot_board", "today_board", "appointments_table", "patient_appointments", "free_slots", "patient_treatments", "sessions_due", "patient_timeline", "care_tab"]) {
        void queryClient.invalidateQueries({ queryKey: [key] });
      }
      onDone();
    },
    onError: failed,
  });
  const busy = book.isPending || record.isPending;

  return (
    <DialogContent
      wide
      title={session ? t("bookSessionTitle", { what: session.label }) : t("bookTitle")}
      footer={
        past ? (
          <Button
            disabled={busy}
            onClick={() => {
              const d = pastChecks.validate({ who: patient, doctor, date, time, minutes, type, notes });
              if (d) record.mutate(d);
            }}
          >
            <CalendarCheck aria-hidden />
            {record.isPending ? t("booking") : t("recordDone")}
          </Button>
        ) : (
          <Button
            disabled={busy}
            onClick={() => {
              const d = checks.validate({ who: lead ? { id: lead.id } : patient, doctor, date, slot, type, notes, confirm });
              if (d) book.mutate(d);
            }}
          >
            <CalendarPlus aria-hidden />
            {book.isPending ? t("booking") : t("book")}
          </Button>
        )
      }
    >
      <div className="flex flex-col gap-4">
        {lead ? (
          <p className="rounded-xl border border-border bg-secondary p-3">{t("forLead", { name: lead.name })}</p>
        ) : (
          <div className="flex flex-wrap items-start gap-3">
            <Field label={t("patient")} error={err("who")} className="min-w-64 flex-1">
              {(a) => <PatientPicker {...a} value={patient} onChange={(p) => (setPatient(p), clear("who"))} />}
            </Field>
            <Button asChild variant="ghost" className="mt-7">
              <Link href="/patients/new" target="_blank">
                <UserPlus aria-hidden />
                {t("newPatient")}
              </Link>
            </Button>
          </div>
        )}
        {!lead && (
          <Checkbox
            label={t("alreadyDone")}
            hint={t("alreadyDoneHint")}
            checked={past}
            onChange={(e) => {
              setPast(e.target.checked);
              setSlot(null);
              setTime("");
              // A past visit: start on today (or the day already chosen, if it isn't in the future).
              if (e.target.checked && date > today) setDate(today);
            }}
          />
        )}
        <div className="grid gap-3 sm:grid-cols-3">
          <Field label={t("doctor")} error={err("doctor")}>
            {(a) => <LibraryCombobox {...a} kind="doctor" value={doctor} onChange={(d) => (setDoctor(d), setSlot(null), clear("doctor"))} />}
          </Field>
          <Field label={past ? t("doneOn") : t("date")} error={err("date")}>
            {(a) => (
              <DatePicker {...a} value={date} max={past ? today : undefined} onChange={(v) => (setDate(v), setSlot(null), setTime(""), clear("date"))} />
            )}
          </Field>
          <Field label={t("type")} error={err("type")}>
            {(a) => (
              <Select {...a} value={type} onChange={(e) => setType(e.target.value as (typeof APPT_TYPES)[number])}>
                {APPT_TYPES.map((x) => (
                  <option key={x} value={x}>
                    {t(`types.${x}`)}
                  </option>
                ))}
              </Select>
            )}
          </Field>
        </div>
        {past ? (
          <>
            <SlotPicker
              past
              doctorId={doctor?.id ?? null}
              date={date}
              value={time && date ? fromIstDateTimeLocal(`${date}T${time}`) : null}
              onChange={(v) => (setTime(istDateTimeLocal(new Date(v)).slice(11)), clear("time"))}
            />
            <div className="grid gap-3 sm:grid-cols-3">
              <Field label={t("doneAt")} hint={t("doneAtHint")} error={pastChecks.error("time")}>
                {(a) => <TimePicker {...a} step={5} value={time} onChange={(v) => (setTime(v), clear("time"))} />}
              </Field>
              <Field label={t("minutes")} hint={t("minutesHint")} error={pastChecks.error("minutes")}>
                {(a) => (
                  <Input
                    {...a}
                    type="number"
                    inputMode="numeric"
                    min={5}
                    max={720}
                    value={minutes}
                    onChange={(e) => (setMinutes(e.target.value), clear("minutes"))}
                  />
                )}
              </Field>
            </div>
          </>
        ) : (
          <SlotPicker doctorId={doctor?.id ?? null} date={date} value={slot} onChange={(v) => (setSlot(v), checks.clear("slot"))} error={checks.error("slot")} />
        )}
        <Field label={t("notes")} error={err("notes")}>
          {(a) => <Textarea {...a} rows={2} maxLength={1000} value={notes} onChange={(e) => (setNotes(e.target.value), clear("notes"))} />}
        </Field>
        {!past && <Checkbox label={t("confirmNow")} hint={t("confirmNowHint")} checked={confirm} onChange={(e) => setConfirm(e.target.checked)} />}
      </div>
    </DialogContent>
  );
}

/** Walk-in: into the doctor's current slot if there is room, otherwise the queue. */
export function WalkInDialog({
  onDone,
  patient: initialPatient = null,
}: {
  onDone: () => void;
  /** From the patient's page: already chosen (owner 08/12/2026: a walk-in for a consultation only). */
  patient?: PatientHit | null;
}) {
  const t = useTranslations("appt");
  const queryClient = useQueryClient();
  const { saved, failed } = useFeedback();
  const [patient, setPatient] = useState<PatientHit | null>(initialPatient);
  const [doctor, setDoctor] = useState<LibraryItem | null>(null);
  const [notes, setNotes] = useState("");
  const [clientId] = useState(newId);
  const checks = useZodForm(walkInSchema);
  const walkIn = useMutation({
    mutationFn: (d: { patient: string; doctor: string | null; notes: string | null }) =>
      rpc<{ queued: boolean; queue_no: number | null }>("book_walk_in", {
        p_patient_id: d.patient,
        p_doctor_id: d.doctor,
        p_notes: d.notes,
        p_client_id: clientId,
      }),
    onSuccess: (r) => {
      saved(r.queued ? t("queued", { n: r.queue_no ?? 0 }) : t("walkInSlot"));
      void queryClient.invalidateQueries({ queryKey: ["today_board"] });
      void queryClient.invalidateQueries({ queryKey: ["slot_board"] });
      void queryClient.invalidateQueries({ queryKey: ["patient_appointments"] });
      onDone();
    },
    onError: failed,
  });
  return (
    <DialogContent
      title={t("walkInTitle")}
      description={t("walkInHint")}
      footer={
        <Button
          disabled={walkIn.isPending}
          onClick={() => {
            const d = checks.validate({ patient, doctor, notes });
            if (d) walkIn.mutate(d);
          }}
        >
          <CalendarPlus aria-hidden />
          {t("walkInButton")}
        </Button>
      }
    >
      <div className="flex flex-col gap-4">
        <div className="flex flex-wrap items-start gap-3">
          <Field label={t("patient")} error={checks.error("patient")} className="min-w-64 flex-1">
            {(a) => <PatientPicker {...a} value={patient} onChange={(p) => (setPatient(p), checks.clear("patient"))} />}
          </Field>
          {!initialPatient && (
            <Button asChild variant="ghost" className="mt-7">
              <Link href="/patients/new" target="_blank">
                <UserPlus aria-hidden />
                {t("newPatient")}
              </Link>
            </Button>
          )}
        </div>
        <Field label={t("doctorOptional")} error={checks.error("doctor")}>
          {(a) => <LibraryCombobox {...a} kind="doctor" value={doctor} onChange={setDoctor} />}
        </Field>
        <Field label={t("notes")} error={checks.error("notes")}>
          {(a) => <Input {...a} maxLength={1000} value={notes} onChange={(e) => (setNotes(e.target.value), checks.clear("notes"))} />}
        </Field>
      </div>
    </DialogContent>
  );
}
