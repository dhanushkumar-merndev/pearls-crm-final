"use client";

import { BellRing, ShieldAlert, X } from "lucide-react";
import { usePathname } from "next/navigation";
import { useTranslations } from "next-intl";
import { useState, useSyncExternalStore } from "react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { currentPushState, isBrave, turnOnPush } from "@/lib/push/web-push";
import { turnOnFailedText, usePushState } from "./push-toggle";

const LATER_KEY = "pearl.pushbar.later";
const LATER_EVENT = "pearl:pushbar-later";

function laterSubscribe(onChange: () => void) {
  window.addEventListener(LATER_EVENT, onChange);
  return () => window.removeEventListener(LATER_EVENT, onChange);
}
function laterRead(): boolean {
  try {
    return window.sessionStorage.getItem(LATER_KEY) === "1";
  } catch {
    return false;
  }
}
function laterSet() {
  try {
    window.sessionStorage.setItem(LATER_KEY, "1");
  } catch {
    // Private window: the bar just goes for this page.
  }
  window.dispatchEvent(new Event(LATER_EVENT));
}

/**
 * Owner 05/12/2026: until pop-ups are on in this browser, every visit asks to turn them on (above
 * every page). "Later" hides it until the next visit (this tab's session). Blocked: how to unblock,
 * with Brave's extra setting. Not on Notifications (its own card is there).
 */
export function PushBar() {
  const t = useTranslations("pushNotify");
  const [state, setState] = usePushState();
  const later = useSyncExternalStore(laterSubscribe, laterRead, () => true);
  const [busy, setBusy] = useState(false);
  const pathname = usePathname();

  if (later || pathname.startsWith("/notifications")) return null;
  if (state !== "ask" && state !== "blocked") return null;

  async function turnOn() {
    setBusy(true);
    try {
      setState(await turnOnPush());
    } catch (e) {
      toast.error(turnOnFailedText(e, t) ?? t("turnOnFailed"), { duration: 20_000 });
      setState(currentPushState());
    } finally {
      setBusy(false);
    }
  }

  return (
    <section
      aria-label={t("barLabel")}
      data-testid="push-bar"
      data-state={state}
      className="mb-3 flex flex-wrap items-center gap-x-3 gap-y-2 rounded-xl border border-border bg-secondary px-3 py-2"
    >
      {state === "ask" ? (
        <BellRing aria-hidden className="size-4 shrink-0 text-text-secondary" />
      ) : (
        <ShieldAlert aria-hidden className="size-4 shrink-0 text-text-secondary" />
      )}
      <p className="min-w-0 flex-1 basis-64">
        {state === "ask" ? (
          <>
            {t("barAsk")}
            {isBrave() && <span className="text-text-secondary"> {t("barBraveTip")}</span>}
          </>
        ) : (
          <>
            {t("barBlocked")} <span className="text-text-secondary">{t("blockedHelp")}</span>
          </>
        )}
      </p>
      {state === "ask" && (
        <Button disabled={busy} onClick={() => void turnOn()}>
          <BellRing aria-hidden />
          {busy ? t("turningOnSlow") : t("turnOn")}
        </Button>
      )}
      <Button variant="ghost" onClick={laterSet}>
        <X aria-hidden />
        {t("later")}
      </Button>
    </section>
  );
}
