const express = require("express");
const { exec } = require("child_process");
const fs = require("fs");
const { greet } = require("./flow");

const app = express();

function shell(command) {
  exec(command, (err, out) => console.log(out));
}

function readConfig(path) {
  return fs.readFileSync(path, "utf8");
}

app.get("/hello", (req, res) => {
  res.send(greet(req.query.name));
});

app.get("/ping", (req, res) => {
  const host = req.query.host;
  shell("ping -c 1 " + host);
  res.send("ok");
});

app.get("/config", (req, res) => {
  const file = "config/" + req.query.file;
  res.send(readConfig(file));
});

app.get("/run", (req, res) => {
  const cmd = req.query.cmd;
  const trimmed = cmd.trim();
  shell(trimmed);
  res.send("done");
});

app.listen(3000);
