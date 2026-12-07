// deno test supabase/functions — the three MT-1b functions with fake
// dependencies (no network, no Supabase).
import { deepStrictEqual, ok as assert } from "node:assert/strict";

const assertEquals = (real: unknown, esperado: unknown) => deepStrictEqual(real, esperado);
const assertStringIncludes = (texto: string, parte: string) =>
  assert(texto.includes(parte), `«${texto}» no incluye «${parte}»`);
import { revisarClave } from "../_shared/comun.ts";
import { enviarConResend, escapar, type Mail, mailInvitacion } from "../_shared/mails.ts";
import { crearHandler as invitar } from "../invitar/handler.ts";
import { crearHandler as aceptar } from "../aceptar/handler.ts";
import { crearHandler as recuperar, MENSAJE } from "../recuperar/handler.ts";

const ok = (data: unknown) => Promise.resolve({ data, error: null });
const mal = (message: string) => Promise.resolve({ data: null, error: { message } });

function pedido(cuerpo: unknown, auth = "Bearer jwt-de-caro"): Request {
  return new Request("http://x/", {
    method: "POST",
    headers: { Authorization: auth, "Content-Type": "application/json" },
    body: JSON.stringify(cuerpo),
  });
}

const FILA = {
  id: 7,
  token: "t0k3n",
  email: "ana@estudio.test",
  rol: "usuario",
  empresa: "Atrium <b>Studio</b>",
  vence: "2026-12-13T12:00:00Z",
};

Deno.test("MT-H4: invitar crea la invitación con el login de quien invita y manda el mail con el link", async () => {
  const llamadas: string[] = [];
  const enviados: { para: string; mail: Mail }[] = [];
  const h = invitar({
    appUrl: "https://app.test/",
    mailConfigurado: true,
    rpcComoUsuario: (auth, fn, args) => {
      llamadas.push(`${auth} ${fn} ${JSON.stringify(args)}`);
      return ok([FILA]);
    },
    rpcServicio: (fn, args) => {
      llamadas.push(`servicio ${fn} ${JSON.stringify(args)}`);
      return ok(null);
    },
    enviar: (para, mail) => {
      enviados.push({ para, mail });
      return Promise.resolve();
    },
  });
  const r = await h(pedido({ email: "Ana@estudio.test", rol: "usuario" }));
  assertEquals(r.status, 200);
  assertEquals(llamadas, [
    'Bearer jwt-de-caro crear_invitacion {"p_email":"Ana@estudio.test","p_rol":"usuario","p_empresa":null}',
    'servicio invitacion_enviada {"p_id":7}',
  ]);
  assertEquals(enviados[0].para, "ana@estudio.test");
  assertStringIncludes(enviados[0].mail.texto, "https://app.test/?invitacion=t0k3n");
  assertStringIncludes(enviados[0].mail.html, "Atrium &lt;b&gt;Studio&lt;/b&gt;");
  assert(!enviados[0].mail.html.includes("<b>Studio</b>"));
});

Deno.test("MT-H4: «Reenviar» renueva la invitación", async () => {
  let fn = "";
  const h = invitar({
    appUrl: "https://app.test",
    mailConfigurado: true,
    rpcComoUsuario: (_a, f) => {
      fn = f;
      return ok([FILA]);
    },
    rpcServicio: () => ok(null),
    enviar: () => Promise.resolve(),
  });
  assertEquals((await h(pedido({ reenviar: 7 }))).status, 200);
  assertEquals(fn, "renovar_invitacion");
});

Deno.test("MT-CA-6: si la base rechaza (cupo lleno, no es administrador) se devuelve su motivo y no sale ningún mail", async () => {
  let enviados = 0;
  const h = invitar({
    appUrl: "https://app.test",
    mailConfigurado: true,
    rpcComoUsuario: () => mal("Usaste 5 de 5 lugares: pedí más al super administrador o desactivá a alguien."),
    rpcServicio: () => ok(null),
    enviar: () => {
      enviados++;
      return Promise.resolve();
    },
  });
  const r = await h(pedido({ email: "ana@estudio.test" }));
  assertEquals(r.status, 400);
  assertEquals((await r.json()).error, "Usaste 5 de 5 lugares: pedí más al super administrador o desactivá a alguien.");
  assertEquals(enviados, 0);
});

Deno.test("MT-H4: sin login o sin mails configurados no se invita a nadie", async () => {
  let creadas = 0;
  const deps = {
    appUrl: "https://app.test",
    rpcComoUsuario: () => {
      creadas++;
      return ok([FILA]);
    },
    rpcServicio: () => ok(null),
    enviar: () => Promise.resolve(),
  };
  assertEquals((await invitar({ ...deps, mailConfigurado: true })(pedido({}, ""))).status, 401);
  const r = await invitar({ ...deps, mailConfigurado: false })(pedido({ email: "ana@estudio.test" }));
  assertEquals(r.status, 503);
  assertStringIncludes((await r.json()).error, "RESEND_API_KEY");
  assertEquals(creadas, 0);
});

Deno.test("MT-H4: si el mail no sale, la invitación queda y se avisa que se puede reenviar", async () => {
  const servicio: string[] = [];
  const h = invitar({
    appUrl: "https://app.test",
    mailConfigurado: true,
    rpcComoUsuario: () => ok([FILA]),
    rpcServicio: (fn) => {
      servicio.push(fn);
      return ok(null);
    },
    enviar: () => Promise.reject(new Error("el servicio de mails respondió 403")),
  });
  const r = await h(pedido({ email: "ana@estudio.test" }));
  assertEquals(r.status, 502);
  assertStringIncludes((await r.json()).error, "Probá «Reenviar»");
  assertEquals(servicio, []); // not marked as sent
});

Deno.test("MT-H5: aceptar reserva el link antes de crear la cuenta, y después la suma a la empresa", async () => {
  const pasos: string[] = [];
  const h = aceptar({
    rpcServicio: (fn) => {
      pasos.push(fn);
      if (fn === "reservar_invitacion") return ok([{ email: "ana@estudio.test" }]);
      if (fn === "usuario_por_mail") return ok(null);
      return ok([{ email: "ana@estudio.test", empresa: "Atrium Studio" }]);
    },
    crearUsuario: (email, clave) => {
      pasos.push(`crear ${email} ${clave}`);
      return Promise.resolve({ id: "u1", error: null });
    },
    cambiarClave: () => Promise.resolve({ error: "no tenía que llamarse" }),
  });
  const r = await h(pedido({ token: "t0k3n", password: "una clave larga" }, ""));
  assertEquals(r.status, 200);
  assertEquals(await r.json(), { email: "ana@estudio.test", empresa: "Atrium Studio" });
  assertEquals(pasos, [
    "reservar_invitacion",
    "usuario_por_mail",
    "crear ana@estudio.test una clave larga",
    "aceptar_invitacion",
  ]);
});

Deno.test("MT-CA-8: con un link vencido o cancelado no se crea ninguna cuenta", async () => {
  let creadas = 0;
  const h = aceptar({
    rpcServicio: () => mal("Esta invitación venció. Pedile al administrador que te la reenvíe."),
    crearUsuario: () => {
      creadas++;
      return Promise.resolve({ id: "u1", error: null });
    },
    cambiarClave: () => Promise.resolve({ error: null }),
  });
  const r = await h(pedido({ token: "viejo", password: "una clave larga" }, ""));
  assertEquals(r.status, 400);
  assertEquals((await r.json()).error, "Esta invitación venció. Pedile al administrador que te la reenvíe.");
  assertEquals(creadas, 0);
});

Deno.test("MT-H5: la contraseña tiene que tener al menos 8 caracteres (se revisa antes que el link)", async () => {
  let llamadas = 0;
  const h = aceptar({
    rpcServicio: () => {
      llamadas++;
      return ok(null);
    },
    crearUsuario: () => Promise.resolve({ id: null, error: null }),
    cambiarClave: () => Promise.resolve({ error: null }),
  });
  const r = await h(pedido({ token: "t", password: "corta" }, ""));
  assertEquals(r.status, 400);
  assertEquals((await r.json()).error, "La contraseña tiene que tener al menos 8 caracteres.");
  assertEquals(llamadas, 0);
  assertEquals(revisarClave("12345678"), null);
  assertStringIncludes(revisarClave("ñ".repeat(37)) ?? "", "como mucho 72");
});

Deno.test("MT-H5: si la cuenta ya existía sin empresa, se le pone la contraseña elegida", async () => {
  const cambios: string[] = [];
  const h = aceptar({
    rpcServicio: (fn) =>
      fn === "usuario_por_mail" ? ok("u9") : ok([{ email: "ana@estudio.test", empresa: "Atrium Studio" }]),
    crearUsuario: () => Promise.resolve({ id: null, error: "no tenía que llamarse" }),
    cambiarClave: (id, clave) => {
      cambios.push(`${id} ${clave}`);
      return Promise.resolve({ error: null });
    },
  });
  assertEquals((await h(pedido({ token: "t", password: "otra clave larga" }, ""))).status, 200);
  assertEquals(cambios, ["u9 otra clave larga"]);
});

function depsRecuperar(puede: boolean, enviados: string[]) {
  return {
    appUrl: "https://app.test",
    mailConfigurado: true,
    rpcServicio: () => ok(puede),
    linkDeRecuperacion: () => Promise.resolve("h4sh"),
    enviar: (para: string, mail: Mail) => {
      enviados.push(`${para} ${mail.texto}`);
      return Promise.resolve();
    },
    registrar: () => {},
  };
}

Deno.test("MT-H7: «Olvidé mi contraseña» manda el link a un usuario activo", async () => {
  const enviados: string[] = [];
  const r = await recuperar(depsRecuperar(true, enviados))(pedido({ email: " Ana@Estudio.test " }, ""));
  assertEquals(r.status, 200);
  assertEquals((await r.json()).mensaje, MENSAJE);
  assertEquals(enviados.length, 1);
  assertStringIncludes(enviados[0], "ana@estudio.test");
  assertStringIncludes(enviados[0], "https://app.test/?recuperar=h4sh");
});

Deno.test("MT-H7: la respuesta es la misma tenga cuenta o no (no revela qué mails existen)", async () => {
  const enviados: string[] = [];
  const r = await recuperar(depsRecuperar(false, enviados))(pedido({ email: "nadie@x.test" }, ""));
  assertEquals(r.status, 200);
  assertEquals((await r.json()).mensaje, MENSAJE);
  assertEquals(enviados, []);
  const fallo = await recuperar({
    ...depsRecuperar(true, enviados),
    enviar: () => Promise.reject(new Error("caído")),
  })(pedido({ email: "ana@estudio.test" }, ""));
  assertEquals((await fallo.json()).mensaje, MENSAJE);
});

Deno.test("Mails: el HTML escapa todo lo que viene de datos", () => {
  assertEquals(escapar(`<a href="x">'&'</a>`), "&lt;a href=&quot;x&quot;&gt;&#39;&amp;&#39;&lt;/a&gt;");
  const m = mailInvitacion({
    empresa: "Obra & Co",
    rol: "admin",
    link: 'https://app.test/?invitacion=a"b',
    vence: FILA.vence,
  });
  assertStringIncludes(m.html, "Obra &amp; Co");
  assertStringIncludes(m.html, "invitacion=a&quot;b");
  assertStringIncludes(m.texto, "como administrador/a");
  assertStringIncludes(m.texto, "13/12/2026");
});

Deno.test("Mails: Resend recibe remitente, destino y asunto; un error vuelve con su motivo", async () => {
  let enviado: Record<string, unknown> = {};
  const fetcher = ((_u: string, init: RequestInit) => {
    enviado = JSON.parse(String(init.body));
    return Promise.resolve(new Response(JSON.stringify({ id: "1" }), { status: 200 }));
  }) as unknown as typeof fetch;
  const mail = { asunto: "Hola", html: "<p>h</p>", texto: "h" };
  await enviarConResend("re_x", "Atrium <a@b.test>", "c@d.test", mail, fetcher, "info@b.test");
  assertEquals(enviado.to, ["c@d.test"]);
  assertEquals(enviado.subject, "Hola");
  assertEquals(enviado.reply_to, "info@b.test"); // the sender has no mailbox: replies go here
  await enviarConResend("re_x", "Atrium <a@b.test>", "c@d.test", mail, fetcher);
  assert(!("reply_to" in enviado));
  const rechaza = (() =>
    Promise.resolve(
      new Response(JSON.stringify({ message: "domain not verified" }), { status: 403 }),
    )) as unknown as typeof fetch;
  let mensaje = "";
  try {
    await enviarConResend("re_x", "a@b.test", "c@d.test", mail, rechaza);
  } catch (e) {
    mensaje = (e as Error).message;
  }
  assertEquals(mensaje, "el servicio de mails respondió 403: domain not verified");
});
