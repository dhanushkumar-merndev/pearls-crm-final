import { z } from "zod";
import {
  dateNearToday,
  fromIstDateTimeLocal,
  istDateString,
  optionalInt,
  optionalItem,
  optionalText,
  requiredChoice,
  requiredDate,
  requiredItem,
  requiredReason,
  requiredTime,
} from "@pearl/shared";

export const APPT_TYPES = ["consultation", "session", "procedure", "surgery", "follow_up", "review"] as const;

const slot = () => z.string({ error: "pickSlot" }).min(1, { error: "pickSlot" });

/** Book: a patient (or a lead), doctor, day, a free slot and the visit type. The database checks capacity. */
export const bookSchema = z.object({
  who: requiredItem(),
  doctor: requiredItem(),
  date: requiredDate(),
  slot: slot(),
  type: requiredChoice(APPT_TYPES),
  notes: optionalText(1000),
  confirm: z.boolean(),
});

/**
 * "Already done" (owner 04/12/2026): a visit, procedure or surgery that already happened, recorded
 * afterwards on its day and time (within a year, not in the future). Saved straight as done.
 */
export const pastBookSchema = (now: () => Date = () => new Date()) =>
  z
    .object({
      who: requiredItem(),
      doctor: requiredItem(),
      date: dateNearToday(366, now),
      time: requiredTime(),
      minutes: optionalInt(5, 720),
      type: requiredChoice(APPT_TYPES),
      notes: optionalText(1000),
    })
    .refine((d) => d.date <= istDateString(now()), { path: ["date"], error: "notFuture" })
    .refine((d) => Date.parse(fromIstDateTimeLocal(`${d.date}T${d.time}`) ?? "") <= now().getTime(), {
      path: ["time"],
      error: "notFuture",
    });

export const walkInSchema = z.object({
  patient: requiredItem(),
  doctor: optionalItem(),
  notes: optionalText(1000),
});

export const cancelSchema = z.object({ reason: requiredReason(300) });

export const rescheduleSchema = z.object({
  doctor: requiredItem(),
  date: requiredDate(),
  slot: slot(),
  reason: optionalText(300),
});
