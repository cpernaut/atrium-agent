import { createClient } from "npm:@supabase/supabase-js@2";
import { APP_URL_POR_DEFECTO, REMITENTE_POR_DEFECTO, RESPONDER_A_POR_DEFECTO } from "../_shared/comun.ts";
import { enviarConResend } from "../_shared/mails.ts";
import { crearHandler } from "./handler.ts";

const url = Deno.env.get("SUPABASE_URL")!;
const anon = Deno.env.get("SUPABASE_ANON_KEY")!;
const servicio = createClient(url, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
  auth: { persistSession: false, autoRefreshToken: false },
});
const resend = Deno.env.get("RESEND_API_KEY") ?? "";

Deno.serve(crearHandler({
  appUrl: Deno.env.get("APP_URL") ?? APP_URL_POR_DEFECTO,
  mailConfigurado: resend !== "",
  rpcComoUsuario: (authorization, fn, args) =>
    createClient(url, anon, {
      global: { headers: { Authorization: authorization } },
      auth: { persistSession: false, autoRefreshToken: false },
    }).rpc(fn, args),
  rpcServicio: (fn, args) => servicio.rpc(fn, args),
  enviar: (para, mail) =>
    enviarConResend(
      resend,
      Deno.env.get("MAIL_FROM") ?? REMITENTE_POR_DEFECTO,
      para,
      mail,
      fetch,
      Deno.env.get("MAIL_REPLY_TO") ?? RESPONDER_A_POR_DEFECTO,
    ),
}));
