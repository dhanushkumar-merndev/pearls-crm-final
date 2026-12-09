/**
 * Stable error codes raised by RPC functions (`raise exception ... message = '<code>'`)
 * and Edge Functions. The UI translates each code (messages/en.json → "errors.<code>").
 * Add new codes here and in the translation file together.
 */
export const ERROR_CODES = [
  "not_allowed",
  "not_signed_in",
  "staff_inactive",
  "not_found",
  "invalid_input",
  "stale_version",
  "rate_limited",
  "series_below_used",
  "unknown_settings_section",
  "file_too_large",
  "file_type_not_allowed",
  "upload_incomplete",
  "merge_conflict",
  "overlap",
  "duplicate",
  "in_use",
  "link_expired",
  "slot_full",
  "doctor_on_leave",
  "holiday",
  "outside_schedule",
  "slot_in_past",
  "invalid_status_change",
  "reason_required",
  "invalid_quantity",
  "discount_exceeds_gross",
  "below_agreed_price",
  "over_allocated",
  "bill_locked",
  "discount_limit",
  "stock_insufficient",
  "expired_batch",
  "batch_required",
  "already_in_final_bill",
  "not_discharged",
  "dates_invalid",
  "surgeon_required",
  "doctor_required",
  "placeholders_left",
  // Phase 8: scanning
  "link_used",
  "too_many_pages",
  "heic_not_supported",
  "file_unreadable",
  // Phase 9: leads
  "amount_locked",
  // Phase 10: WhatsApp
  "whatsapp_off",
  "opted_out",
  "outside_window",
  "not_configured",
  "whatsapp_api",
  "templates_off",
  "budget_reached",
  // Phase 13: BDM
  "outside_office",
  "selfie_required",
  "day_not_started",
  "day_ended",
  "visit_open",
  "break_open",
  // Phase 18: asking the admin to start the day away from the office
  "day_already_started",
  // Phase 14: backup and purge
  "not_backed_up",
  "not_purgeable",
  // Leads: a new or changed next-call time can't be in the past
  "followup_in_past",
  // Appointments → WhatsApp reminder through the clinic's own WhatsApp
  "reminder_not_upcoming",
  "no_reminder_template",
  "not_in_past",
  "emi_exists",
  "emi_over_agreed",
  "emi_down_over_approved",
  "emi_down_unpaid",
  "emi_remaining_over",
  "emi_finance_mode",
  "treatment_fully_billed",
  "cancel_finance_first",
  "stock_already_used",
  "payment_locked",
] as const;

export type ErrorCode = (typeof ERROR_CODES)[number];

/**
 * Postgres errors that reach the app from direct table writes (admin master data).
 * RPCs raise our own codes instead.
 */
const SQLSTATE_CODES: Record<string, ErrorCode> = {
  "23P01": "overlap", // exclusion constraint, e.g. overlapping doctor hours or leaves
  "23505": "duplicate", // unique constraint
  "23503": "in_use", // foreign key: something still points at this row
  "23514": "invalid_input", // check constraint
  "22P02": "invalid_input", // bad text for a number/uuid
  "42501": "not_allowed", // RLS or missing privilege
};

export function toErrorCode(value: unknown): ErrorCode | "unknown" {
  if (!value) return "unknown";
  if (typeof value === "object") {
    const code = "code" in value ? String((value as { code: unknown }).code) : "";
    const message = "message" in value ? String((value as { message: unknown }).message) : "";
    if ((ERROR_CODES as readonly string[]).includes(message)) return message as ErrorCode;
    if (code === "P0001") return "unknown";
    return SQLSTATE_CODES[code] ?? "unknown";
  }
  const message = String(value);
  return (ERROR_CODES as readonly string[]).includes(message) ? (message as ErrorCode) : "unknown";
}
