const express = require("express");
const router = express.Router();

router.get("/users/:id", (req, res) => {
  const id = req.params.id;
  res.send("<h1>User " + id + "</h1>");
});

router.get("/search", (req, res) => {
  const q = req.query.q;
  res.redirect(q);
});

module.exports = router;
