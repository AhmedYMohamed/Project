from sqlalchemy import Column, String, Boolean, DateTime, func, CheckConstraint, ForeignKey, Unicode, Index, text
from sqlalchemy.orm import relationship, backref

from app.core.database import BaseOps 

class User(BaseOps):
    __tablename__ = "User"
    __table_args__ = (
        CheckConstraint(
            "(isAnonymous = 1) OR (email IS NOT NULL) OR (phoneNumber IS NOT NULL)",
            name="CK_User_ContactInfo"
        ),
        Index("IX_User_HashedNationalId", "hashedNationalId", unique=True, mssql_where=text("hashedNationalId IS NOT NULL")),
        Index("IX_User_SyndicateId", "syndicateId", unique=True, mssql_where=text("syndicateId IS NOT NULL")),
        Index("IX_User_LawyerQrCode", "lawyerQrCode", unique=True, mssql_where=text("lawyerQrCode IS NOT NULL")),
        {'schema': 'dbo'}
    )

    # Primary Key
    userId = Column("userId", String(450), primary_key=True, index=True)
    
    # Attributes
    isAnonymous = Column("isAnonymous", Boolean, nullable=False, default=False)
    createdAt = Column("createdAt", DateTime, nullable=False, server_default=func.getutcdate())
    role = Column("role", String(50), nullable=False, default="citizen")
    
    email = Column("email", String(256), nullable=True)
    phoneNumber = Column("phoneNumber", String(20), nullable=True)
    hashedNationalId = Column("hashedNationalId", String(256), nullable=True)
    hashedDeviceId = Column("hashedDeviceId", String(256), nullable=True)
    passwordHash = Column(String(256), nullable=True)
    fcmToken = Column("fcmToken", String(500), nullable=True)

    # Lawyer Module Fields
    lawyerId = Column("lawyerId", String(450), ForeignKey("dbo.User.userId", ondelete="NO ACTION"), nullable=True)
    syndicateId = Column("syndicateId", String(100), nullable=True)
    digitalSignatureUrl = Column("digitalSignatureUrl", Unicode(2048), nullable=True)
    lawyerQrCode = Column("lawyerQrCode", String(256), nullable=True)

    # Relationships
    reports = relationship("Report", foreign_keys="[Report.userId]", back_populates="user")
    citizens = relationship("User", foreign_keys=[lawyerId], backref=backref("lawyer", remote_side=[userId]))

    def __repr__(self):
        return f"<User(userId={self.userId}, role={self.role})>"