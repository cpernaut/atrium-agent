import { createClient } from "npm:@supabase/supabase-js@2";
import { APP_URL_POR_DEFECTO, REMITENTE_POR_DEFECTO, RESPONDER_A_POR_DEFECTO } from "../_shared/comun.ts";
import { enviarConResend } from "../_shared/mails.ts";
import { crearHandler } from "./handler.ts";

const servicio = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
  auth: { persistSession: false, autoRefreshToken: false },
});
const resend = Deno.env.get("RESEND_API_KEY") ?? "";

Deno.serve(crearHandler({
  appUrl: Deno.env.get("APP_URL") ?? APP_URL_POR_DEFECTO,
  mailConfigurado: resend !== "",
  rpcServicio: (fn, args) => servicio.rpc(fn, args),
  linkDeRecuperacion: async (email) => {
    const { data, error } = await servicio.auth.admin.generateLink({ type: "recovery", email });
    if (error) throw new Error(error.message);
    return data?.properties?.hashed_token ?? null;
  },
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
