"use client";

import { useQuery, useQueryClient } from "@tanstack/react-query";
import { Bell, BellRing, ListChecks, Volume2, VolumeX } from "lucide-react";
import Link from "next/link";
import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useEffect, useEffectEvent, useState } from "react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuLabel,
  DropdownMenuSeparator,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu";
import { getSupabaseBrowser } from "@/lib/supabase/client";
import {
  type Notification,
  markNotificationRead,
  NOTIFICATION_COLUMNS,
  NotificationText,
} from "@/components/notifications/notification-text";
import { usePushState } from "@/components/notifications/push-toggle";
import { ding, dingMuted, setDingMuted, unlockDingOnFirstGesture } from "@/lib/push/ding";
import { joinSignedIn } from "@/lib/realtime";
import { useMe } from "@/lib/use-me";

/** Bell with unread count (the newest 10; "See all notifications" opens the full list). Realtime pushes new ones; no polling. */
export function NotificationBell({ staffId }: { staffId: string }) {
  const t = useTranslations("notifications");
  const tp = useTranslations("pushNotify");
  const [push] = usePushState();
  // The desk hears new alerts (owner 05/12/2026): reception and admins, mutable per browser.
  const role = useMe()?.role;
  const rings = role === "receptionist" || role === "admin";
  const [muted, setMuted] = useState(() => typeof window !== "undefined" && dingMuted());
  const queryClient = useQueryClient();
  const queryKey = ["notifications", staffId];
  const router = useRouter();
  // The newest alert pops up inside the page too (owner 09/12/2026: "I sent hi, no notification"): the
  // computer pop-up is held back while a CRM tab is in front, and the ding needs a click first.
  const showAlert = useEffectEvent((n: Notification) => {
    if (document.visibilityState !== "visible" || !n.title) return;
    toast(n.title, {
      id: `notification-${n.id}`,
      description: n.body ?? undefined,
      duration: 12_000,
      action: n.link
        ? {
            label: t("open"),
            onClick: () => {
              opened(n);
              router.push(n.link as string);
            },
          }
        : undefined,
    });
  });

  const { data } = useQuery({
    queryKey,
    queryFn: async () => {
      const { data, error } = await getSupabaseBrowser()
        .from("notifications")
        .select(NOTIFICATION_COLUMNS)
        .order("created_at", { ascending: false })
        .limit(10);
      if (error) throw error;
      return data as Notification[];
    },
  });
  // The real number of unread ones, not just those among the newest 10.
  const { data: unreadCount } = useQuery({
    queryKey: [...queryKey, "unread"],
    queryFn: async () => {
      const { count, error } = await getSupabaseBrowser()
        .from("notifications")
        .select("id", { count: "exact", head: true })
        .is("read_at", null);
      if (error) throw error;
      return count ?? 0;
    },
  });

  useEffect(() => {
    const supabase = getSupabaseBrowser();
    const channel = supabase
      .channel(`notifications:${staffId}`)
      .on(
        "postgres_changes",
        {
          event: "INSERT",
          schema: "public",
          table: "notifications",
          filter: `recipient_id=eq.${staffId}`,
        },
        (payload) => {
          if (rings) ding(String((payload.new as { id?: string }).id ?? Date.now()));
          showAlert(payload.new as Notification);
          void queryClient.invalidateQueries({ queryKey: ["notifications", staffId] });
        },
      );
    const leave = joinSignedIn(channel);
    const unlock = rings ? unlockDingOnFirstGesture() : undefined;
    return () => {
      unlock?.();
      leave();
    };
  }, [staffId, queryClient, rings]);

  function toggleSound() {
    setDingMuted(!muted);
    setMuted(!muted);
    if (muted) ding("test", true);
  }

  const unread = unreadCount ?? data?.filter((n) => !n.read_at).length ?? 0;

  async function markAllRead() {
    await getSupabaseBrowser().rpc("mark_notifications_read", { p_ids: null });
    await queryClient.invalidateQueries({ queryKey: ["notifications"] });
  }

  function opened(n: Notification) {
    if (!n.read_at)
      void markNotificationRead(n.id).then(() =>
        queryClient.invalidateQueries({ queryKey: ["notifications"] }),
      );
  }

  return (
    <DropdownMenu>
      <DropdownMenuTrigger asChild>
        <Button
          variant="ghost"
          size="icon"
          className="relative"
          aria-label={`${t("label")}: ${unread > 99 ? t("unreadOver") : t("unread", { count: unread })}`}
        >
          <Bell aria-hidden />
          {unread > 0 && (
            <span className="absolute top-1.5 right-1.5 inline-flex min-w-5 items-center justify-center rounded-full bg-status-critical px-1 text-[0.75rem] font-bold text-destructive-foreground">
              {unread > 99 ? "99+" : unread}
            </span>
          )}
        </Button>
      </DropdownMenuTrigger>
      {/* Never taller than the screen: the heading and "Mark all as read" stay put, the list scrolls. */}
      <DropdownMenuContent
        align="end"
        collisionPadding={12}
        className="flex max-h-[min(32rem,calc(var(--radix-dropdown-menu-content-available-height)-0.5rem))] w-80 flex-col"
      >
        <DropdownMenuLabel>{t("unread", { count: unread })}</DropdownMenuLabel>
        {(data ?? []).length === 0 && <p className="px-3 py-4 text-text-secondary">{t("empty")}</p>}
        <div className="-mx-1.5 min-h-0 flex-1 overflow-y-auto overscroll-contain px-1.5">
          {(data ?? []).map((n) => (
            <DropdownMenuItem
              key={n.id}
              asChild={Boolean(n.link)}
              onSelect={() => opened(n)}
              className="flex-col items-start gap-0.5 py-2"
            >
              {n.link ? (
                <Link href={n.link}>
                  <NotificationText n={n} />
                </Link>
              ) : (
                <NotificationText n={n} />
              )}
            </DropdownMenuItem>
          ))}
        </div>
        <DropdownMenuSeparator />
        {unread > 0 && (
          <DropdownMenuItem onSelect={markAllRead}>{t("markAllRead")}</DropdownMenuItem>
        )}
        <DropdownMenuItem asChild>
          <Link href="/notifications">
            <ListChecks aria-hidden />
            {t("seeAll")}
          </Link>
        </DropdownMenuItem>
        {rings && (
          <DropdownMenuItem onSelect={(e) => { e.preventDefault(); toggleSound(); }}>
            {muted ? <VolumeX aria-hidden /> : <Volume2 aria-hidden />}
            {muted ? t("soundOff") : t("soundOn")}
          </DropdownMenuItem>
        )}
        {push === "ask" && (
          <DropdownMenuItem asChild>
            <Link href="/notifications">
              <BellRing aria-hidden />
              {tp("bellItem")}
            </Link>
          </DropdownMenuItem>
        )}
      </DropdownMenuContent>
    </DropdownMenu>
  );
}
