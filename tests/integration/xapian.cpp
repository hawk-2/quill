#include <xapian.h>

// Local ABI test. No C++ exception may escape to the Zig caller.
extern "C" int probe_xapian() noexcept {
    try {
        Xapian::WritableDatabase db("", Xapian::DB_BACKEND_INMEMORY);
        Xapian::Document doc;
        doc.add_posting("quill", 1);
        auto id = db.add_document(doc);
        Xapian::Enquire search(db);
        search.set_query(Xapian::Query("quill"));
        auto hits = search.get_mset(0, 1);
        if (hits.size() != 1 || *hits.begin() != id) return 1;
        try {
            db.get_document(id + 1);
            return 2;
        } catch (const Xapian::DocNotFoundError&) {
            return 0;
        }
    } catch (const Xapian::Error&) {
        return 3;
    } catch (...) {
        return 4;
    }
}
