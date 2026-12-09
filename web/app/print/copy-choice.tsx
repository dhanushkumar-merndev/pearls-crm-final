"use client";

import { useTranslations } from "next-intl";
import { useSyncExternalStore } from "react";

export type CopyKind = "original" | "duplicate";

// The copy word the person chose on this print page (owner 09/12/2026: "Original or Duplicate, I need
// to be able to change it"). The first print is Original and later ones Duplicate by themselves; the
// choice only changes the word on this paper. Nothing is saved and the print count is unchanged.
let chosen: CopyKind | null = null;
const listeners = new Set<() => void>();
const subscribe = (fn: () => void) => (listeners.add(fn), () => void listeners.delete(fn));
const choose = (v: CopyKind) => {
  chosen = v;
  listeners.forEach((fn) => fn());
};

function useCopy(initial: CopyKind) {
  return useSyncExternalStore(subscribe, () => chosen ?? initial, () => initial);
}

/** The "Original" / "Duplicate" word on the paper; follows the toolbar's choice. */
export function CopyLabel({ initial, labels }: { initial: CopyKind; labels: Record<CopyKind, string> }) {
  return <>{labels[useCopy(initial)]}</>;
}

/** Toolbar buttons: print this paper as Original or Duplicate. */
export function CopyChoice({ initial }: { initial: CopyKind }) {
  const t = useTranslations("print");
  const value = useCopy(initial);
  return (
    <div role="group" aria-label={t("copyAs")} className="copy-choice">
      {(["original", "duplicate"] as const).map((k) => (
        <button key={k} type="button" aria-pressed={value === k} onClick={() => choose(k)}>
          {t(k)}
        </button>
      ))}
    </div>
  );
}
