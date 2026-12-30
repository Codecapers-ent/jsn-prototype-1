import { serve } from "@hono/node-server";
import { Hono } from "hono";

const app = new Hono();
app.get("/", (c) => c.html("<h1>Hello!</h1>"));
app.get("/api/hello/:name", (c) => c.json({ hello: c.req.param("name") }));

serve({ fetch: app.fetch, port: 3000, hostname: "localhost" }, () => {
  console.log("Open http://localhost:3000");
});
